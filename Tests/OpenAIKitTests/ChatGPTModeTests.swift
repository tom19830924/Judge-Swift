import Foundation
import Foundry
import HTTPKit
import TestSupport
import Testing

@testable import OpenAIKit

/// 記下用戶端要了幾次 token、有沒有要求換新的
final class TokenSource: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var requests: [Bool] = []

    var provide: @Sendable (Bool) async throws -> ChatGPTTokens {
        { [self] forceRefresh in
            let count = lock.withLock {
                requests.append(forceRefresh)
                return requests.count
            }
            return ChatGPTTokens(
                accessToken: "A\(count)", refreshToken: "R", expiresAt: .distantFuture, accountID: "acct_1")
        }
    }
}

@Suite("OpenAIClient 的 ChatGPT 模式")
struct ChatGPTModeTests {
    let tokens = TokenSource()

    func makeClient(_ transport: FakeTransport) -> OpenAIClient {
        OpenAIClient(
            baseURL: OpenAIClient.chatGPTBaseURL, authorization: .chatGPT(tokens.provide), model: "gpt-test",
            transport: transport, retry: .none)
    }

    func send(_ client: OpenAIClient) async throws -> OpenAIResponse {
        try await client.send(
            client.makeRequest(instructions: "S", input: [["role": "user", "content": "嗨"]]))
    }

    /// 一段串流：先是推理和文字兩個項目完成，最後的 completed 裡 output 是空的
    let stream = """
        event: response.created
        data: {"type":"response.created","response":{"id":"resp_1","status":"in_progress"}}

        data: {"type":"response.output_text.delta","delta":"好"}

        data: {"type":"response.output_item.done","output_index":1,
        data: "item":{"id":"msg_1","type":"message","content":[{"type":"output_text","text":"好的"}]}}

        data: {"type":"response.output_item.done","output_index":0,"item":{"id":"rs_1","type":"reasoning","summary":[]}}

        data: {"type":"response.completed","response":{"id":"resp_1","status":"completed",
        data: "output":[{"id":"rs_1","type":"reasoning","encrypted_content":"ENC"}],
        data: "usage":{"input_tokens":10,"output_tokens":3}}}

        data: [DONE]

        """

    @Test("打 Codex 的端點，帶上 token、帳號 id，一定要串流")
    func buildsRequest() async throws {
        let transport = FakeTransport(json: stream)
        _ = try await send(makeClient(transport))
        let request = await transport.requests[0]
        #expect(request.url.absoluteString == "https://chatgpt.com/backend-api/codex/responses")
        #expect(request.headers["authorization"] == "Bearer A1")
        #expect(request.headers["chatgpt-account-id"] == "acct_1")
        #expect(request.headers["accept"] == "text/event-stream")
        let body = try await transport.requestBody(0)
        #expect(body["stream"] == true)
        #expect(body["store"] == false)
    }

    @Test("從項目完成的事件組回完整回覆，照位置排；用量和狀態從 completed 拿")
    func assemblesFromItems() async throws {
        let response = try await send(makeClient(FakeTransport(json: stream)))
        #expect(response.status == "completed")
        #expect(response.output.map(\.type) == ["reasoning", "message"])
        #expect(response.output[1].text == "好的")
        #expect(response.usage?.inputTokens == 10)
    }

    @Test("推理的加密內容只出現在 completed 裡時，補回對應的項目")
    func backfillsEncryptedContent() async throws {
        let response = try await send(makeClient(FakeTransport(json: stream)))
        #expect(response.output[0].encryptedContent == "ENC")
    }

    @Test("項目完成的事件都沒有時，用 completed 裡的 output")
    func fallsBackToCompletedOutput() throws {
        let body =
            #"data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"嗨"}]}]}}"#
        #expect(try OpenAIStream.response(from: Data(body.utf8)).output.first?.text == "嗨")
    }

    @Test("串流裡回報失敗、或沒等到完成就斷了，都報錯")
    func reportsStreamFailures() {
        let failed = #"data: {"type":"response.failed","response":{"error":{"message":"壞了"}}}"#
        #expect(throws: OpenAIError.self) { _ = try OpenAIStream.response(from: Data(failed.utf8)) }
        let cut = #"data: {"type":"response.output_item.done","item":{"type":"message"}}"#
        #expect(throws: OpenAIError.self) { _ = try OpenAIStream.response(from: Data(cut.utf8)) }
    }

    @Test("401 時要一組新的 token 再試一次")
    func refreshesOn401() async throws {
        let transport = FakeTransport(replies: [.json(#"{"error":"expired"}"#, status: 401), .json(stream)])
        _ = try await send(makeClient(transport))
        #expect(tokens.requests == [false, true])
        #expect(await transport.requests[1].headers["authorization"] == "Bearer A2")
    }

    @Test("額度用完時給專門的錯誤")
    func reportsUsageLimit() async {
        let transport = FakeTransport(json: #"{"error":{"code":"usage_limit_reached"}}"#, status: 429)
        do {
            _ = try await send(makeClient(transport))
            Issue.record("應該要丟錯")
        } catch let error as OpenAIError {
            #expect(error.message.contains("額度用完"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }
}
