import Foundation
import Foundry
import HTTPKit
import TestSupport
import Testing

@testable import OpenAIKit

/// 測試用的時鐘：睡覺不真的等，只把時間往前推
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_700_000_000)
    private(set) var sleeps: [Duration] = []

    var now: @Sendable () -> Date { { [self] in lock.withLock { current } } }
    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            lock.withLock {
                sleeps.append(duration)
                current += Double(duration.components.seconds)
            }
        }
    }
}

/// 組一個帶帳號 id 的假 JWT（簽章部分隨便填，程式不驗）
func fakeJWT(accountID: String) -> String {
    let payload = #"{"https://api.openai.com/auth":{"chatgpt_account_id":"\#(accountID)"}}"#
    let encoded = Data(payload.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    return "e30.\(encoded).sig"
}

@Suite("ChatGPT 登入")
struct ChatGPTAuthTests {
    let clock = FakeClock()

    func makeAuth(_ replies: [FakeTransport.Reply]) -> (ChatGPTAuth, FakeTransport) {
        let transport = FakeTransport(replies: replies)
        return (ChatGPTAuth(transport: transport, sleep: clock.sleep, now: clock.now), transport)
    }

    var tokenReply: FakeTransport.Reply {
        .json(#"{"access_token":"\#(fakeJWT(accountID: "acct_1"))","refresh_token":"R2","expires_in":3600}"#)
    }

    @Test("要代碼：解出代碼和間隔，間隔是字串也認得")
    func requestsDeviceCode() async throws {
        let (auth, transport) = makeAuth([
            .json(#"{"device_auth_id":"D1","user_code":"ABCD-1234","interval":"7"}"#)
        ])
        let code = try await auth.requestDeviceCode()
        #expect(code == ChatGPTDeviceCode(deviceAuthID: "D1", userCode: "ABCD-1234", interval: .seconds(7)))
        let request = await transport.requests[0]
        #expect(request.url.absoluteString == "https://auth.openai.com/api/accounts/deviceauth/usercode")
        #expect(try await transport.requestBody(0) == ["client_id": .string(ChatGPTAuth.clientID)])
    }

    @Test("還沒登入時繼續等，登入完成後用授權碼換 token，帳號 id 從 token 裡解出來")
    func waitsThenExchanges() async throws {
        let (auth, transport) = makeAuth([
            .json(#"{"error":"pending"}"#, status: 403),
            .json(#"{"error":{"code":"deviceauth_authorization_pending"}}"#, status: 400),
            .json(#"{"authorization_code":"C1","code_verifier":"V1"}"#),
            tokenReply,
        ])
        let tokens = try await auth.waitForLogin(
            ChatGPTDeviceCode(deviceAuthID: "D1", userCode: "U1", interval: .seconds(5)))
        #expect(tokens.accountID == "acct_1")
        #expect(tokens.refreshToken == "R2")
        #expect(clock.sleeps == [.seconds(5), .seconds(5), .seconds(5)])
        // 等待登入的請求和換 token 的請求
        #expect(try await transport.requestBody(0) == ["device_auth_id": "D1", "user_code": "U1"])
        let exchange = await transport.requests[3]
        #expect(exchange.url.absoluteString == "https://auth.openai.com/oauth/token")
        let form = String(decoding: exchange.body ?? Data(), as: UTF8.self)
        #expect(form.contains("grant_type=authorization_code"))
        #expect(form.contains("code=C1"))
        #expect(form.contains("code_verifier=V1"))
        #expect(form.contains("deviceauth%2Fcallback"))
    }

    @Test("被要求放慢時，間隔加長")
    func slowsDown() async throws {
        let (auth, _) = makeAuth([
            .json(#"{"error":"slow_down"}"#, status: 400),
            .json(#"{"authorization_code":"C1","code_verifier":"V1"}"#),
            tokenReply,
        ])
        _ = try await auth.waitForLogin(
            ChatGPTDeviceCode(deviceAuthID: "D1", userCode: "U1", interval: .seconds(5)))
        #expect(clock.sleeps == [.seconds(5), .seconds(10)])
    }

    @Test("被拒絕就報錯，不要一直等")
    func failsOnRejection() async {
        let (auth, _) = makeAuth([.json(#"{"error":"access_denied"}"#, status: 400)])
        await #expect(throws: ChatGPTAuthError.self) {
            _ = try await auth.waitForLogin(
                ChatGPTDeviceCode(deviceAuthID: "D1", userCode: "U1", interval: .seconds(5)))
        }
    }

    @Test("等超過時限就放棄")
    func timesOut() async {
        // 一直回「還沒登入」
        let transport = FakeTransport(replies: [], fallback: .json(#"{}"#, status: 403))
        let waiting = ChatGPTAuth(transport: transport, sleep: clock.sleep, now: clock.now)
        do {
            _ = try await waiting.waitForLogin(
                ChatGPTDeviceCode(deviceAuthID: "D1", userCode: "U1", interval: .seconds(60)))
            Issue.record("應該要逾時")
        } catch let error as ChatGPTAuthError {
            #expect(error.message.contains("等太久"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }

    @Test("用 refresh token 換新的，失效時講清楚要重新登入")
    func refreshes() async throws {
        let (auth, transport) = makeAuth([tokenReply, .json(#"{"error":"invalid_grant"}"#, status: 400)])
        let tokens = try await auth.refresh("R1")
        #expect(tokens.refreshToken == "R2")
        #expect(tokens.expiresAt == clock.now().addingTimeInterval(3600))
        let form = String(decoding: await transport.requests[0].body ?? Data(), as: UTF8.self)
        #expect(form.contains("grant_type=refresh_token"))
        #expect(form.contains("refresh_token=R1"))
        await #expect(throws: ChatGPTAuthError.self) { _ = try await auth.refresh("R2") }
    }

    @Test("表單的值裡 + / = 這類字元都要編碼")
    func encodesForm() {
        #expect(ChatGPTAuth.formEncoded("a+b/c=d e") == "a%2Bb%2Fc%3Dd%20e")
        #expect(ChatGPTAuth.formEncoded("rt_ABC-1.x~") == "rt_ABC-1.x~")
    }

    @Test("帳號 id 從 JWT 解出來，格式不對時回 nil")
    func decodesAccountID() {
        #expect(ChatGPTAuth.accountID(from: fakeJWT(accountID: "acct_9")) == "acct_9")
        #expect(ChatGPTAuth.accountID(from: "not-a-jwt") == nil)
        #expect(ChatGPTAuth.accountID(from: "e30.e30.sig") == nil)
    }
}
