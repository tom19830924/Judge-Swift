import Foundation
import Foundry
import OpenAIKit
import TestSupport
import Testing

@testable import JudgeKit

/// 組一個帶帳號 id 的假 JWT（簽章部分隨便填，程式不驗）
func fakeJWT(accountID: String) -> String {
    let payload = #"{"https://api.openai.com/auth":{"chatgpt_account_id":"\#(accountID)"}}"#
    let encoded = Data(payload.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    return "e30.\(encoded).sig"
}

/// 換 token 的回應
func tokenReply(refresh: String) -> FakeTransport.Reply {
    .json(
        #"{"access_token":"\#(fakeJWT(accountID: "acct_1"))","refresh_token":"\#(refresh)","expires_in":3600}"#
    )
}

@Suite("ChatGPT 登入的 token")
struct ChatGPTSessionTests {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let path = NSTemporaryDirectory() + "chatgpt-" + UUID().uuidString + ".auth.json"

    func tokens(_ refresh: String, expiresIn: TimeInterval = 3600) -> ChatGPTTokens {
        ChatGPTTokens(
            accessToken: "A-\(refresh)", refreshToken: refresh, expiresAt: now.addingTimeInterval(expiresIn),
            accountID: "acct_1")
    }

    func makeSession(_ replies: [FakeTransport.Reply] = []) -> (ChatGPTSession, FakeTransport) {
        let transport = FakeTransport(replies: replies)
        let now = now
        let auth = ChatGPTAuth(transport: transport, sleep: { _ in }, now: { now })
        return (
            ChatGPTSession(path: path, loginCommand: "judge login demo", auth: auth, now: { now }), transport
        )
    }

    @Test("還沒登入時講要打哪個指令")
    func requiresLogin() async {
        let (session, _) = makeSession()
        do {
            _ = try await session.tokens()
            Issue.record("應該要丟錯")
        } catch let error as RuntimeError {
            #expect(error.message.contains("judge login demo"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }

    @Test("存起來的 token 只有自己讀得到，讀回來一樣")
    func savesPrivately() throws {
        defer { try? FileManager.default.removeItem(atPath: path) }
        try ChatGPTSession.save(tokens("R1"), to: path)
        try ChatGPTSession.save(tokens("R2"), to: path)
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try ChatGPTSession.load(from: path) == tokens("R2"))
        #expect(!FileManager.default.fileExists(atPath: path + ".tmp"))
    }

    @Test("還沒過期就直接用，不去換")
    func usesValidTokens() async throws {
        defer { try? FileManager.default.removeItem(atPath: path) }
        try ChatGPTSession.save(tokens("R1"), to: path)
        let (session, transport) = makeSession()
        #expect(try await session.tokens().refreshToken == "R1")
        #expect(await transport.requestCount == 0)
    }

    @Test("快過期就先換新，換到的馬上存回檔案")
    func refreshesBeforeExpiry() async throws {
        defer { try? FileManager.default.removeItem(atPath: path) }
        try ChatGPTSession.save(tokens("R1", expiresIn: 60), to: path)
        let (session, _) = makeSession([tokenReply(refresh: "R2")])
        #expect(try await session.tokens().refreshToken == "R2")
        #expect(try ChatGPTSession.load(from: path)?.refreshToken == "R2")
    }

    @Test("被拒絕時，檔案被重新登入換掉的話用新的，不用去換")
    func picksUpNewLogin() async throws {
        defer { try? FileManager.default.removeItem(atPath: path) }
        try ChatGPTSession.save(tokens("R1"), to: path)
        let (session, transport) = makeSession()
        _ = try await session.tokens()
        try ChatGPTSession.save(tokens("NEW"), to: path)
        #expect(try await session.tokens(forceRefresh: true).refreshToken == "NEW")
        #expect(await transport.requestCount == 0)
    }

    @Test("被拒絕而檔案沒變時，用 refresh token 換新")
    func refreshesWhenRejected() async throws {
        defer { try? FileManager.default.removeItem(atPath: path) }
        try ChatGPTSession.save(tokens("R1"), to: path)
        let (session, _) = makeSession([tokenReply(refresh: "R2")])
        _ = try await session.tokens()
        #expect(try await session.tokens(forceRefresh: true).refreshToken == "R2")
    }

    @Test("refresh token 失效時，講清楚要重新登入")
    func explainsExpiredLogin() async throws {
        defer { try? FileManager.default.removeItem(atPath: path) }
        try ChatGPTSession.save(tokens("R1", expiresIn: 0), to: path)
        let (session, _) = makeSession([.json(#"{"error":"invalid_grant"}"#, status: 400)])
        do {
            _ = try await session.tokens()
            Issue.record("應該要丟錯")
        } catch let error as RuntimeError {
            #expect(error.message.contains("重新登入：judge login demo"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }

    @Test("同時有好幾個請求要換新時只換一次，舊的 refresh token 不會被用兩次")
    func refreshesOnce() async throws {
        defer { try? FileManager.default.removeItem(atPath: path) }
        try ChatGPTSession.save(tokens("R1", expiresIn: 0), to: path)
        let (session, transport) = makeSession([tokenReply(refresh: "R2")])
        async let first = session.tokens()
        async let second = session.tokens()
        let results = try await [first, second]
        #expect(results.map(\.refreshToken) == ["R2", "R2"])
        #expect(await transport.requestCount == 1)
    }

    @Test("檔案壞掉時報錯，不要當成沒登入")
    func rejectsBrokenFile() throws {
        defer { try? FileManager.default.removeItem(atPath: path) }
        try "{".write(toFile: path, atomically: true, encoding: .utf8)
        #expect(throws: RuntimeError.self) { _ = try ChatGPTSession.load(from: path) }
    }
}
