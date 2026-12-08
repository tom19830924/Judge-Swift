import Foundation
import Foundry
import GeminiKit
import TestSupport
import Testing

@testable import JudgeKit

@Suite("Gemini 轉接器")
struct GeminiModelTests {
    func makeModel(_ transport: FakeTransport, effort: String? = nil) -> GeminiModel {
        GeminiModel(
            client: GeminiClient(
                baseURL: "https://x", apiKey: "K", model: "gemini-test", transport: transport, retry: .none),
            provider: "mixroute", thinkingLevel: effort)
    }

    var adapter: GeminiModel { makeModel(FakeTransport(json: toolBody)) }

    let toolBody = """
        {"candidates":[{"content":{"role":"model","parts":[
          {"text":"先想","thought":true},
          {"functionCall":{"name":"get_weather","args":{"city":"台北"},"id":"call_1"},"thoughtSignature":"SIG1"}]},
          "finishReason":"STOP"}],
        "usageMetadata":{"promptTokenCount":135,"candidatesTokenCount":22,"thoughtsTokenCount":98}}
        """

    func send(_ body: String) async throws -> ModelResponse {
        try await makeModel(FakeTransport(json: body)).complete(
            ModelRequest(system: "S", messages: [.user("嗨")]))
    }

    @Test("推理摘要和工具呼叫翻成通用區塊，原文對得上；呼叫工具時 STOP 也算 toolUse")
    func translatesResponse() async throws {
        let response = try await send(toolBody)
        #expect(response.toolCalls == [ToolCall(id: "call_1", name: "get_weather", input: ["city": "台北"])])
        #expect(response.raw?.count == 2)
        #expect(response.raw?[1]?["thoughtSignature"] == "SIG1")
        #expect(response.stopReason == .toolUse)
        // 輸出量是回答加推理
        #expect(response.usage == Usage(inputTokens: 135, outputTokens: 120))
    }

    func part(_ json: JSONValue) throws -> GeminiPart {
        try json.decode(as: GeminiPart.self)
    }

    @Test("掛著簽章的空文字要留著，沒有簽章的空文字略過")
    func keepsSignedEmptyText() throws {
        #expect(GeminiModel.contentBlock(from: try part(["text": "", "thoughtSignature": "S"])) == .text(""))
        #expect(GeminiModel.contentBlock(from: try part(["text": ""])) == nil)
    }

    @Test("舊版模型沒給工具呼叫 id，自己產一個")
    func generatesMissingCallID() throws {
        guard
            case .toolCall(let call) = GeminiModel.contentBlock(
                from: try part(["functionCall": ["name": "t"]]))
        else {
            Issue.record("應該是工具呼叫")
            return
        }
        #expect(call.id.hasPrefix("call_"))
    }

    @Test("請求帶上 system、工具和推理設定，模型那方的角色叫 model")
    func buildsRequest() async throws {
        let transport = FakeTransport(json: toolBody)
        let spec = ToolSpec(name: "read_file", description: "讀檔", inputSchema: ["type": "object"])
        _ = try await makeModel(transport, effort: "high").complete(
            ModelRequest(system: "S", messages: [.user("嗨"), .assistant("好"), .user("再一次")], tools: [spec]))
        let body = try await transport.requestBody(0)
        #expect(body["systemInstruction"] == ["parts": [["text": "S"]]])
        #expect(
            body["generationConfig"]?["thinkingConfig"] == ["includeThoughts": true, "thinkingLevel": "high"])
        #expect(body["contents"]?.arrayValue?.map { $0["role"] } == ["user", "model", "user"])
    }

    @Test("自己產的回覆用原文送回，簽章留在原本的 part 上")
    func replaysOwnRaw() {
        let message = Message(
            role: .assistant, content: [.text("")],
            raw: [["text": "", "thoughtSignature": "SIG"]], provider: "mixroute", model: "gemini-test")
        let contents = adapter.contents([.user("嗨"), message])
        #expect(contents[1].parts == [["text": "", "thoughtSignature": "SIG"]])
    }

    @Test("別家的回覆：推理不送；每個沒簽章的工具呼叫都補假簽章，不只這一輪的")
    func convertsForeignMessages() {
        let earlier = Message(
            role: .assistant, content: [.toolCall(ToolCall(id: "toolu_0", name: "t"))], provider: "p",
            model: "claude")
        let current = Message(
            role: .assistant,
            content: [
                .reasoning(Reasoning(text: "想")),
                .toolCall(ToolCall(id: "toolu_1", name: "t", input: ["a": 1])),
            ],
            provider: "p", model: "claude")
        let contents = adapter.contents([
            .user("一"), earlier, .toolResults([ToolResult(callID: "toolu_0", content: "好")]),
            .user("二"), current,
        ])
        // 實測過：上一輪的工具結果跟用戶的新訊息併成一則時，Gemini 也要求上一輪的呼叫有簽章
        #expect(contents[1].parts[0]["thoughtSignature"] == .string(GeminiModel.placeholderSignature))
        // 推理被拿掉，只剩工具呼叫
        #expect(contents[4].parts.count == 1)
        #expect(contents[4].parts[0]["functionCall"] == ["name": "t", "args": ["a": 1], "id": "toolu_1"])
        #expect(contents[4].parts[0]["thoughtSignature"] == .string(GeminiModel.placeholderSignature))
    }

    @Test("自己的工具呼叫已經有真的簽章，不會被假簽章蓋掉")
    func keepsRealSignatures() {
        let own = Message(
            role: .assistant, content: [.toolCall(ToolCall(id: "call_1", name: "t"))],
            raw: [["functionCall": ["name": "t", "id": "call_1"], "thoughtSignature": "REAL"]],
            provider: "mixroute", model: "gemini-test")
        #expect(adapter.contents([.user("嗨"), own])[1].parts[0]["thoughtSignature"] == "REAL")
    }

    @Test("工具結果帶上工具名稱；呼叫送出時沒帶 id，結果也不帶")
    func buildsFunctionResponses() {
        let withID = Message(
            role: .assistant, content: [.toolCall(ToolCall(id: "call_1", name: "get_weather"))],
            raw: [["functionCall": ["name": "get_weather", "id": "call_1"], "thoughtSignature": "S"]],
            provider: "mixroute", model: "gemini-test")
        let withoutID = Message(
            role: .assistant, content: [.toolCall(ToolCall(id: "call_generated", name: "read_file"))],
            raw: [["functionCall": ["name": "read_file"], "thoughtSignature": "S"]],
            provider: "mixroute", model: "gemini-test")
        let contents = adapter.contents([
            .user("嗨"), withID, .toolResults([ToolResult(callID: "call_1", content: "18 度")]),
            withoutID, .toolResults([ToolResult(callID: "call_generated", content: "壞了", isError: true)]),
        ])
        #expect(
            contents[2].parts[0]["functionResponse"] == [
                "name": "get_weather", "id": "call_1", "response": ["output": "18 度"],
            ])
        #expect(
            contents[4].parts[0]["functionResponse"] == ["name": "read_file", "response": ["error": "壞了"]])
    }

    @Test("空的訊息不送")
    func skipsEmptyMessages() {
        let onlyReasoning = Message(
            role: .assistant, content: [.reasoning(Reasoning(text: "想"))], provider: "p", model: "claude")
        #expect(adapter.contents([.user("嗨"), onlyReasoning, .user("再一次")]).map(\.role) == ["user", "user"])
    }

    @Test("定義：effort 打錯字時列出可以填的值，建出來的模型標上 provider")
    func definition() throws {
        let endpoint = ModelEndpoint(
            provider: "mixroute", baseURL: "https://x", apiKey: "K", model: "gemini-test")
        #expect(try GeminiAPI.definition.create(endpoint).provider == "mixroute")
        var bad = endpoint
        bad.options = ["effort": "max"]
        #expect(throws: InvalidSetting.self) { _ = try GeminiAPI.definition.create(bad) }
    }
}
