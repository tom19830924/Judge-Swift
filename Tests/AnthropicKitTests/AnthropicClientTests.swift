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
            baseURL: "https://api.example.com/",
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
            baseURL: "https://x", apiKey: "K", model: "m", maxTokens: 42)
        let request = client.makeRequest(system: [.text("S")], messages: [.user("嗨")])
        #expect(request.model == "m")
        #expect(request.maxTokens == 42)
        // 沒工具時整個欄位不送：有些相容閘道不接受空陣列
        #expect(request.tools == nil)
        // 沒開延伸思考時也一樣不送
        #expect(request.thinking == nil)
    }

    @Test("推理的參數、effort 和推理塊編碼成 API 的欄位名稱")
    func encodesThinkingWireFormat() async throws {
        let transport = FakeTransport(json: successBody)
        let request = AnthropicRequest(
            model: "m", maxTokens: 16_000, system: [.text("S")],
            messages: [
                AnthropicMessage(role: .assistant, content: [.thinking("先想一下", signature: "SIG")])
            ],
            thinking: .adaptive(display: "summarized"),
            outputConfig: AnthropicOutputConfig(effort: .xhigh),
        )
        _ = try await makeClient(transport).send(request)
        let body = try await transport.requestBody(0)

        #expect(body["thinking"]?["type"] == "adaptive")
        #expect(body["thinking"]?["display"] == "summarized")
        // 舊寫法在新模型上會 400，不能出現
        #expect(body["thinking"]?["budget_tokens"] == nil)
        #expect(body["output_config"]?["effort"] == "xhigh")

        let block = body["messages"]?.arrayValue?[0]["content"]?.arrayValue?[0]
        #expect(block?["type"] == "thinking")
        #expect(block?["thinking"] == "先想一下")
        #expect(block?["signature"] == "SIG")
        // 用不到的欄位不要出現在線路上
        #expect(block?["text"] == nil)
    }

    @Test("關掉推理只送 type，沒有 display")
    func encodesDisabledThinking() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeClient(transport).send(
            AnthropicRequest(model: "m", maxTokens: 1, system: [], messages: [], thinking: .disabled))
        let body = try await transport.requestBody(0)
        #expect(body["thinking"] == ["type": "disabled"])
        #expect(body["output_config"] == nil)
    }

    @Test("回應裡的 thinking 欄位解得出來")
    func decodesThinkingBlock() async throws {
        let body = """
            {"content":[{"type":"thinking","thinking":"想","signature":"SIG"}],"stop_reason":"end_turn"}
            """
        let response = try await makeClient(FakeTransport(json: body)).send(
            AnthropicRequest(model: "m", maxTokens: 1, system: [], messages: []))
        #expect(response.content[0].thinking == "想")
        #expect(response.content[0].signature == "SIG")
    }

    @Test("工具的 block 和定義編碼成 API 的欄位名稱")
    func encodesToolWireFormat() async throws {
        let transport = FakeTransport(json: successBody)
        let withTools = AnthropicRequest(
            model: "m", maxTokens: 1, system: [.text("S")],
            messages: [
                AnthropicMessage(
                    role: .assistant,
                    content: [.toolUse(id: "c1", name: "read_file", input: ["path": "a.txt"])]),
                AnthropicMessage(
                    role: .user, content: [.toolResult(toolUseID: "c1", content: "內容", isError: true)]),
            ],
            tools: [AnthropicTool(name: "read_file", description: "讀檔", inputSchema: ["type": "object"])],
        )
        _ = try await makeClient(transport).send(withTools)
        let body = try await transport.requestBody(0)

        let call = body["messages"]?.arrayValue?[0]["content"]?.arrayValue?[0]
        #expect(call?["type"] == "tool_use")
        #expect(call?["id"] == "c1")
        #expect(call?["input"]?["path"] == "a.txt")

        let result = body["messages"]?.arrayValue?[1]["content"]?.arrayValue?[0]
        #expect(result?["type"] == "tool_result")
        #expect(result?["tool_use_id"] == "c1")
        #expect(result?["content"] == "內容")
        #expect(result?["is_error"] == true)

        #expect(body["tools"]?.arrayValue?[0]["input_schema"]?["type"] == "object")
        // 用不到的欄位不要出現在線路上
        #expect(call?["text"] == nil)
        #expect(result?["name"] == nil)
    }

    @Test("回應裡的 tool_use 解得出 id、名稱和參數")
    func parsesToolUse() async throws {
        let body = """
            {"content":[{"type":"tool_use","id":"c1","name":"read_file","input":{"path":"a.txt"}}],
            "stop_reason":"tool_use"}
            """
        let response = try await makeClient(FakeTransport(json: body)).send(request())
        #expect(response.stopReason == "tool_use")
        #expect(response.content[0].id == "c1")
        #expect(response.content[0].name == "read_file")
        #expect(response.content[0].input?["path"]?.stringValue == "a.txt")
        // tool_use 不是文字，不該被接進去
        #expect(response.text.isEmpty)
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
