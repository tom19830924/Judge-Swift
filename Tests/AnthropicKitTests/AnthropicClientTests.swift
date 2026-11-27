import Foundation
import Foundry
import HTTPKit
import TestSupport
import Testing

@testable import AnthropicKit

@Suite("AnthropicClient")
struct AnthropicClientTests {
    func makeClient(_ transport: FakeTransport) -> AnthropicClient {
        AnthropicClient(
            baseUrl: "https://api.example.com/",
            apiKey: "K",
            model: "claude-test",
            transport: transport,
            retry: .none,
        )
    }

    let successBody = """
        {"content":[{"type":"text","text":"你好"}],"stop_reason":"end_turn",
        "usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":2,"cache_read_input_tokens":3}}
        """

    func request() -> AnthropicRequest {
        AnthropicRequest(
            model: "claude-test", maxTokens: 100, system: [.text("S")], messages: [.user("嗨")])
    }

    @Test("成功回應解出內容、停止原因和用量")
    func parsesResponse() async throws {
        let transport = FakeTransport(json: successBody)
        let response = try await makeClient(transport).send(request())
        #expect(response.text == "你好")
        #expect(response.stopReason == "end_turn")
        #expect(response.usage?.inputTokens == 10)
        #expect(response.usage?.cacheCreationInputTokens == 2)
        #expect(response.usage?.cacheReadInputTokens == 3)
    }

    @Test("網址會去掉結尾斜線，標頭帶上 api key")
    func buildsRequest() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeClient(transport).send(request())
        let httpRequest = await transport.requests[0]
        #expect(httpRequest.url.absoluteString == "https://api.example.com/v1/messages")
        #expect(httpRequest.headers["x-api-key"] == "K")
        #expect(httpRequest.headers["anthropic-version"] == "2023-06-01")
        #expect(httpRequest.method == "POST")
    }

    @Test("送出的 JSON 欄位名稱符合 API 格式")
    func encodesWireFormat() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeClient(transport).send(request())
        let body = try await transport.requestBody(0)
        #expect(body["model"] == "claude-test")
        #expect(body["max_tokens"] == 100)
        #expect(body["system"]?.arrayValue?[0]["text"] == "S")
        let message = body["messages"]?.arrayValue?[0]
        #expect(message?["role"] == "user")
        #expect(message?["content"]?.arrayValue?[0]["text"] == "嗨")
    }

    @Test("快取斷點會編碼成 cache_control")
    func encodesCacheControl() async throws {
        let transport = FakeTransport(json: successBody)
        let marked = AnthropicRequest(
            model: "m", maxTokens: 1, system: [.text("S", cacheControl: .ephemeral)],
            messages: [.user("嗨", cacheControl: .ephemeral)])
        _ = try await makeClient(transport).send(marked)
        let body = try await transport.requestBody(0)
        #expect(body["system"]?.arrayValue?[0]["cache_control"]?["type"] == "ephemeral")
        #expect(
            body["messages"]?.arrayValue?[0]["content"]?.arrayValue?[0]["cache_control"]?["type"]
                == "ephemeral")
    }

    @Test("沒有快取斷點時不會出現 cache_control 欄位")
    func omitsCacheControl() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeClient(transport).send(request())
        let body = try await transport.requestBody(0)
        #expect(body["system"]?.arrayValue?[0]["cache_control"] == nil)
    }

    @Test("多個文字 block 會合併，其他型別略過")
    func joinsTextBlocks() {
        let response = AnthropicResponse(content: [
            .text("一"),
            AnthropicContentBlock(type: "thinking", text: "不要這個"),
            .text("二"),
        ])
        #expect(response.text == "一二")
    }

    @Test("makeRequest 會套用用戶端的 model 和 maxTokens")
    func makesRequestWithDefaults() {
        let client = AnthropicClient(
            baseUrl: "https://x", apiKey: "K", model: "m", maxTokens: 42)
        let request = client.makeRequest(system: [.text("S")], messages: [.user("嗨")])
        #expect(request.model == "m")
        #expect(request.maxTokens == 42)
    }

    @Test("上下文超長的 400 會轉成專屬錯誤")
    func mapsContextTooLong() async throws {
        let transport = FakeTransport(
            json: #"{"error":{"message":"prompt is too long: 210000 tokens > 200000 maximum"}}"#,
            status: 400)
        do {
            _ = try await makeClient(transport).send(request())
            Issue.record("應該要丟錯")
        } catch let error as AnthropicError {
            #expect(error.message.contains("上下文上限"))
        }
    }

    @Test("其他 400 維持原本的 HTTP 錯誤")
    func keepsOtherErrors() async throws {
        let transport = FakeTransport(json: #"{"error":{"message":"invalid model"}}"#, status: 400)
        await #expect(throws: HTTPError.self) {
            _ = try await makeClient(transport).send(request())
        }
    }

    @Test("判斷是不是上下文超長")
    func detectsContextTooLong() {
        #expect(AnthropicClient.isContextTooLong("prompt is too long: 210000 tokens"))
        #expect(AnthropicClient.isContextTooLong("Maximum context length exceeded"))
        #expect(!AnthropicClient.isContextTooLong("invalid api key"))
    }
}
