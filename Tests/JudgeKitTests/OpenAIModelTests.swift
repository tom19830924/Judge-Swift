import Foundation
import Foundry
import OpenAIKit
import TestSupport
import Testing

@testable import JudgeKit

@Suite("OpenAI 轉接器")
struct OpenAIModelTests {
    func makeModel(_ transport: FakeTransport, effort: String? = nil) -> OpenAIModel {
        OpenAIModel(
            client: OpenAIClient(
                baseURL: "https://x", apiKey: "K", model: "gpt-test", transport: transport, retry: .none),
            provider: "mixroute", effort: effort)
    }

    var adapter: OpenAIModel { makeModel(FakeTransport(json: textBody)) }

    let textBody = """
        {"status":"completed","output":[
          {"id":"rs_1","type":"reasoning","content":[],"encrypted_content":"ENC",
           "summary":[{"type":"summary_text","text":"算一下"}]},
          {"id":"msg_1","type":"message","phase":"final_answer","role":"assistant",
           "content":[{"type":"output_text","text":"餘數是 23。"}]}],
        "usage":{"input_tokens":137,"input_tokens_details":{"cached_tokens":100},"output_tokens":80}}
        """

    let toolBody = """
        {"status":"completed","output":[
          {"id":"fc_1","type":"function_call","arguments":"{\\"city\\":\\"台北\\"}","call_id":"call_1","name":"get_weather"}]}
        """

    func send(_ body: String) async throws -> ModelResponse {
        try await makeModel(FakeTransport(json: body)).complete(
            ModelRequest(system: "S", messages: [.user("嗨")]))
    }

    @Test("推理和文字翻成通用區塊，每塊的原文對得上，用量算進快取")
    func translatesResponse() async throws {
        let response = try await send(textBody)
        #expect(
            response.content == [
                .reasoning(Reasoning(id: reasoningID(response), text: "算一下")), .text("餘數是 23。"),
            ])
        #expect(response.raw?.count == 2)
        #expect(response.raw?[1]?["phase"] == "final_answer")
        #expect(response.stopReason == .end)
        #expect(response.usage == Usage(inputTokens: 137, outputTokens: 80, cacheReadTokens: 100))
    }

    func reasoningID(_ response: ModelResponse) -> String {
        if case .reasoning(let reasoning) = response.content.first { return reasoning.id }
        return ""
    }

    @Test("function_call 翻成工具呼叫：用 call_id、參數從 JSON 字串解成物件")
    func translatesFunctionCall() async throws {
        let response = try await send(toolBody)
        #expect(response.toolCalls == [ToolCall(id: "call_1", name: "get_weather", input: ["city": "台北"])])
        #expect(response.stopReason == .toolUse)
    }

    @Test("被輸出上限截斷時是 maxTokens")
    func mapsIncomplete() {
        #expect(
            OpenAIModel.stopReason(status: "incomplete", incomplete: "max_output_tokens", hasCalls: false)
                == .maxTokens)
        #expect(
            OpenAIModel.stopReason(status: "incomplete", incomplete: "content_filter", hasCalls: false)
                == .other)
    }

    @Test("請求帶上 system、工具、推理設定，不讓服務商存對話")
    func buildsRequest() async throws {
        let transport = FakeTransport(json: textBody)
        let spec = ToolSpec(name: "read_file", description: "讀檔", inputSchema: ["type": "object"])
        _ = try await makeModel(transport, effort: "high").complete(
            ModelRequest(system: "S", messages: [.user("嗨")], tools: [spec]))
        let body = try await transport.requestBody(0)
        #expect(body["instructions"] == "S")
        #expect(body["reasoning"] == ["effort": "high", "summary": "auto"])
        #expect(body["store"] == false)
        #expect(body["tools"]?.arrayValue?.first?["name"] == "read_file")
        #expect(body["input"] == [["role": "user", "content": [["type": "input_text", "text": "嗨"]]]])
    }

    @Test("自己產的回覆用原文送回，但拿掉項目 id")
    func replaysOwnRawWithoutIDs() {
        let message = Message(
            role: .assistant, content: [.reasoning(Reasoning(text: "算")), .text("好")],
            raw: [
                ["id": "rs_1", "type": "reasoning", "encrypted_content": "ENC", "summary": []],
                ["id": "msg_1", "type": "message", "phase": "final_answer", "content": []],
            ],
            provider: "mixroute", model: "gpt-test")
        let items = adapter.input([message])
        #expect(items[0] == ["type": "reasoning", "encrypted_content": "ENC", "summary": []])
        #expect(items[1] == ["type": "message", "phase": "final_answer", "content": []])
    }

    @Test("原文裡的推理沒有加密內容就不送")
    func dropsReasoningWithoutEncryptedContent() {
        #expect(OpenAIModel.replay(["type": "reasoning", "summary": []]) == nil)
    }

    @Test("別家的回覆用通用格式：推理不送，文字變 output_text，工具參數變 JSON 字串")
    func convertsForeignMessages() {
        let message = Message(
            role: .assistant,
            content: [
                .reasoning(Reasoning(text: "想")), .text(""), .text("我查一下"),
                .toolCall(ToolCall(id: "toolu_1", name: "get_weather", input: ["city": "台北"])),
            ],
            raw: [["type": "thinking"], ["type": "text"], ["type": "text"], ["type": "tool_use"]],
            provider: "mixroute", model: "claude")
        let items = adapter.input([message])
        #expect(items.count == 2)
        #expect(items[0] == ["role": "assistant", "content": [["type": "output_text", "text": "我查一下"]]])
        #expect(
            items[1] == [
                "type": "function_call", "call_id": "toolu_1", "name": "get_weather",
                "arguments": #"{"city":"台北"}"#,
            ])
    }

    @Test("工具結果每個一項，排在同一則的用戶文字前面")
    func splitsToolResults() {
        let message = Message(
            role: .user,
            content: [
                .text("補充一下"), .toolResult(ToolResult(callID: "call_1", content: "18 度")),
                .toolResult(ToolResult(callID: "call_2", content: "壞了", isError: true)),
            ])
        let items = OpenAIModel.userItems(message)
        #expect(items.map { $0["type"] } == ["function_call_output", "function_call_output", nil])
        #expect(items[0]["call_id"] == "call_1")
        #expect(items[1]["output"] == "壞了")
        #expect(items[2]["role"] == "user")
    }

    @Test("定義：effort 打錯字時列出可以填的值，建出來的模型標上 provider")
    func definition() throws {
        let endpoint = ModelEndpoint(
            provider: "mixroute", baseURL: "https://x", apiKey: "K", model: "gpt-test")
        let model = try OpenAIAPI.definition.create(endpoint)
        #expect(model.provider == "mixroute")
        var bad = endpoint
        bad.options = ["effort": "hgih"]
        #expect(throws: InvalidSetting.self) { _ = try OpenAIAPI.definition.create(bad) }
    }
}
