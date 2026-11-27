import Foundation
import JudgeCore
import JudgeNet
import JudgeTestSupport
import Testing

@testable import AnthropicKit

@Suite("AnthropicClient")
struct AnthropicClientTests {
    func makeClient(_ transport: FakeTransport, promptCache: Bool = true) -> AnthropicClient {
        AnthropicClient(
            baseUrl: "https://api.example.com/",
            apiKey: "K",
            model: "claude-test",
            promptCache: promptCache,
            transport: transport,
            retry: .none,
        )
    }

    let successBody = """
        {"content":[{"type":"text","text":"你好"}],"stop_reason":"end_turn",
        "usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":2,"cache_read_input_tokens":3}}
        """

    @Test("成功回應解出文字、停止原因和用量")
    func parsesResponse() async throws {
        let transport = FakeTransport(json: successBody)
        let response = try await makeClient(transport).complete(
            ModelRequest(system: "S", messages: [.user("嗨")]))
        #expect(response.text == "你好")
        #expect(response.stopReason == .end)
        #expect(response.rawStopReason == "end_turn")
        // input 已包含快取讀寫的部分
        #expect(response.usage == Usage(inputTokens: 15, outputTokens: 5, cacheWriteTokens: 2, cacheReadTokens: 3))
    }

    @Test("網址會去掉結尾斜線，標頭帶上 api key")
    func buildsRequest() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeClient(transport).complete(ModelRequest(system: "S", messages: [.user("嗨")]))
        let request = await transport.requests[0]
        #expect(request.url.absoluteString == "https://api.example.com/v1/messages")
        #expect(request.headers["x-api-key"] == "K")
        #expect(request.headers["anthropic-version"] == "2023-06-01")
        #expect(request.method == "POST")
    }

    @Test("多個文字 block 會合併")
    func joinsTextBlocks() {
        let wire = WireResponse(
            content: [
                WireResponseBlock(type: "text", text: "一"),
                WireResponseBlock(type: "thinking", text: "不要這個"),
                WireResponseBlock(type: "text", text: "二"),
            ], stopReason: "end_turn", usage: nil)
        #expect(AnthropicClient.response(from: wire).text == "一二")
    }

    @Test("停止原因的歸類")
    func mapsStopReason() {
        #expect(AnthropicClient.stopReason(from: "end_turn") == .end)
        #expect(AnthropicClient.stopReason(from: "stop_sequence") == .end)
        #expect(AnthropicClient.stopReason(from: "max_tokens") == .maxTokens)
        #expect(AnthropicClient.stopReason(from: "tool_use") == .other)
        #expect(AnthropicClient.stopReason(from: nil) == .other)
    }

    @Test("沒有用量資訊時回 nil")
    func missingUsage() {
        #expect(AnthropicClient.usage(from: nil) == nil)
        #expect(AnthropicClient.usage(from: WireUsage(inputTokens: nil, outputTokens: 3)) == nil)
    }

    @Test("快取斷點標在 system 和最後兩則用戶訊息")
    func marksCacheBreakpoints() throws {
        let request = ModelRequest(
            system: "S",
            messages: [.user("一"), .assistant("A"), .user("二"), .assistant("B"), .user("三")])
        let wire = AnthropicClient.wireRequest(request, model: "m", maxTokens: 100, promptCache: true)
        #expect(wire.system[0].cacheControl != nil)
        let marked = wire.messages.map { $0.content[0].cacheControl != nil }
        #expect(marked == [false, false, true, false, true])
    }

    @Test("關掉快取時不會有任何斷點")
    func noCacheMarkers() {
        let request = ModelRequest(system: "S", messages: [.user("一"), .user("二")])
        let wire = AnthropicClient.wireRequest(request, model: "m", maxTokens: 100, promptCache: false)
        #expect(wire.system[0].cacheControl == nil)
        #expect(wire.messages.allSatisfy { $0.content[0].cacheControl == nil })
    }

    @Test("送出的 JSON 欄位名稱符合 API 格式")
    func encodesWireFormat() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeClient(transport, promptCache: false).complete(
            ModelRequest(system: "S", messages: [.user("嗨")]))
        let body = try await transport.requestBody(0)
        #expect(body["model"] == "claude-test")
        #expect(body["max_tokens"] == 16_000)
        #expect(body["system"]?.arrayValue?[0]["text"] == "S")
        let message = body["messages"]?.arrayValue?[0]
        #expect(message?["role"] == "user")
        #expect(message?["content"]?.arrayValue?[0]["text"] == "嗨")
    }

    @Test("上下文超長的 400 會轉成專屬錯誤")
    func mapsContextTooLong() async throws {
        let transport = FakeTransport(
            json: #"{"error":{"message":"prompt is too long: 210000 tokens > 200000 maximum"}}"#, status: 400)
        do {
            _ = try await makeClient(transport).complete(ModelRequest(system: "S", messages: [.user("嗨")]))
            Issue.record("應該要丟錯")
        } catch let error as ModelError {
            #expect(error.message.contains("上下文上限"))
        }
    }

    @Test("其他 400 維持原本的 HTTP 錯誤")
    func keepsOtherErrors() async throws {
        let transport = FakeTransport(json: #"{"error":{"message":"invalid model"}}"#, status: 400)
        await #expect(throws: HTTPError.self) {
            _ = try await makeClient(transport).complete(ModelRequest(system: "S", messages: [.user("嗨")]))
        }
    }

    @Test("判斷是不是上下文超長")
    func detectsContextTooLong() {
        #expect(isContextTooLong("prompt is too long: 210000 tokens"))
        #expect(isContextTooLong("Maximum context length exceeded"))
        #expect(!isContextTooLong("invalid api key"))
    }
}
