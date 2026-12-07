import AnthropicKit
import Foundation
import Foundry
import HTTPKit
import TestSupport
import Testing

@testable import JudgeKit

@Suite("Anthropic 轉接器")
struct AnthropicModelTests {
    func makeModel(_ transport: FakeTransport, promptCache: Bool = true) -> AnthropicModel {
        AnthropicModel(
            client: AnthropicClient(
                baseURL: "https://x", apiKey: "K", model: "claude-test",
                transport: transport, retry: .none),
            promptCache: promptCache,
        )
    }

    let successBody = """
        {"content":[{"type":"text","text":"你好"}],"stop_reason":"end_turn",
        "usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":2,"cache_read_input_tokens":3}}
        """

    @Test("把 SDK 的回應翻成 Judge 的 ModelResponse")
    func translatesResponse() async throws {
        let model = makeModel(FakeTransport(json: successBody))
        let response = try await model.complete(ModelRequest(system: "S", messages: [.user("嗨")]))
        #expect(response.text == "你好")
        #expect(response.stopReason == .end)
        #expect(response.rawStopReason == "end_turn")
        // input 要加上快取讀寫才是這次送進去的總量
        #expect(
            response.usage
                == Usage(inputTokens: 15, outputTokens: 5, cacheWriteTokens: 2, cacheReadTokens: 3))
    }

    @Test("模型名稱來自底層的用戶端")
    func exposesModelName() {
        #expect(makeModel(FakeTransport(json: successBody)).model == "claude-test")
    }

    @Test("停止原因的歸類")
    func mapsStopReason() {
        #expect(AnthropicModel.stopReason(from: "end_turn") == .end)
        #expect(AnthropicModel.stopReason(from: "stop_sequence") == .end)
        #expect(AnthropicModel.stopReason(from: "max_tokens") == .maxTokens)
        #expect(AnthropicModel.stopReason(from: "tool_use") == .toolUse)
        #expect(AnthropicModel.stopReason(from: nil) == .other)
    }

    @Test("沒有用量資訊時回 nil")
    func missingUsage() {
        #expect(AnthropicModel.usage(from: nil) == nil)
        #expect(AnthropicModel.usage(from: AnthropicUsage(outputTokens: 3)) == nil)
    }

    @Test("快取斷點標在 system 和最後兩則用戶訊息")
    func marksCacheBreakpoints() {
        let messages: [Message] = [.user("一"), .assistant("A"), .user("二"), .assistant("B"), .user("三")]
        let wire = AnthropicModel.messages(messages, promptCache: true)
        let marked = wire.map { $0.content[0].cacheControl != nil }
        #expect(marked == [false, false, true, false, true])
        #expect(AnthropicModel.systemBlocks("S", promptCache: true)[0].cacheControl != nil)
    }

    @Test("多塊內容時，斷點標在最後一塊")
    func marksLastBlock() {
        let message = Message(
            role: .user,
            content: [
                .toolResult(ToolResult(callID: "a", content: "1")),
                .toolResult(ToolResult(callID: "b", content: "2")),
            ])
        let wire = AnthropicModel.messages([message], promptCache: true)
        #expect(wire[0].content.map { $0.cacheControl != nil } == [false, true])
    }

    @Test("關掉快取時不會有任何斷點")
    func noCacheMarkers() {
        let wire = AnthropicModel.messages([.user("一"), .user("二")], promptCache: false)
        #expect(wire.allSatisfy { $0.content[0].cacheControl == nil })
        #expect(AnthropicModel.systemBlocks("S", promptCache: false)[0].cacheControl == nil)
    }

    @Test("請求說不要快取時，即使設定開著也不標斷點")
    func honorsRequestCacheFlag() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeModel(transport).complete(
            ModelRequest(system: "S", messages: [.user("嗨")], cachePrompt: false))
        let sent = try await transport.requestBody(0)
        #expect(sent["system"]?.arrayValue?.first?["cache_control"] == nil)
        #expect(sent["messages"]?.arrayValue?.first?["content"]?.arrayValue?.first?["cache_control"] == nil)
    }

    @Test("角色會對應過去")
    func mapsRoles() {
        let wire = AnthropicModel.messages([.user("一"), .assistant("二")], promptCache: false)
        #expect(wire.map(\.role) == [.user, .assistant])
    }

    @Test("SDK 的上下文超長錯誤翻成通用的 ModelError")
    func translatesContextTooLong() async throws {
        let transport = FakeTransport(json: #"{"error":"prompt is too long"}"#, status: 400)
        do {
            _ = try await makeModel(transport).complete(ModelRequest(system: "S", messages: [.user("嗨")]))
            Issue.record("應該要丟錯")
        } catch let error as ModelError {
            #expect(error.message.contains("上下文上限"))
        }
    }

    @Test("工具呼叫和結果翻成 API 的 block 格式")
    func translatesToolBlocks() {
        let call = AnthropicModel.block(
            .toolCall(ToolCall(id: "c1", name: "read_file", input: ["path": "a.txt"])))
        #expect(call.type == "tool_use")
        #expect(call.id == "c1")
        #expect(call.name == "read_file")
        #expect(call.input?["path"]?.stringValue == "a.txt")

        let result = AnthropicModel.block(
            .toolResult(ToolResult(callID: "c1", content: "壞了", isError: true)))
        #expect(result.type == "tool_result")
        #expect(result.toolUseID == "c1")
        #expect(result.content == "壞了")
        #expect(result.isError == true)
    }

    @Test("回應裡的 tool_use 翻成 ToolCall")
    func parsesToolUse() async throws {
        let body = """
            {"content":[{"type":"text","text":"我查一下"},
            {"type":"tool_use","id":"c1","name":"read_file","input":{"path":"a.txt"}}],
            "stop_reason":"tool_use"}
            """
        let model = makeModel(FakeTransport(json: body))
        let response = try await model.complete(ModelRequest(system: "S", messages: [.user("嗨")]))
        #expect(response.text == "我查一下")
        #expect(response.stopReason == .toolUse)
        #expect(
            response.toolCalls == [ToolCall(id: "c1", name: "read_file", input: ["path": "a.txt"])])
    }

    @Test("欄位不齊或不認得的 block 會略過，不讓整則回應壞掉")
    func skipsBadBlocks() {
        #expect(AnthropicModel.contentBlock(from: .text("")) == nil)
        #expect(
            AnthropicModel.contentBlock(from: AnthropicContentBlock(type: "tool_use", id: "c1")) == nil)
        #expect(AnthropicModel.contentBlock(from: AnthropicContentBlock(type: "thinking")) == nil)
    }

    @Test("工具定義會送進請求，沒工具時整個欄位不送")
    func sendsTools() async throws {
        let spec = ToolSpec(
            name: "read_file", description: "讀檔", inputSchema: ToolSpec.objectSchema(["path": "路徑"]))
        let wire = AnthropicModel.tool(spec)
        #expect(wire.name == "read_file")
        #expect(wire.inputSchema["properties"]?["path"] != nil)

        let transport = FakeTransport(json: successBody)
        _ = try await makeModel(transport).complete(
            ModelRequest(system: "S", messages: [.user("嗨")], tools: [spec]))
        let sent = try await transport.requestBody(0)
        let tool = sent["tools"]?.arrayValue?.first
        #expect(tool?["name"]?.stringValue == "read_file")
        #expect(tool?["input_schema"]?["type"]?.stringValue == "object")

        let bare = FakeTransport(json: successBody)
        _ = try await makeModel(bare).complete(ModelRequest(system: "S", messages: [.user("嗨")]))
        #expect(try await bare.requestBody(0)["tools"] == nil)
    }
}

@Suite("Anthropic 服務商定義")
struct AnthropicProvidersTests {
    @Test("兩個定義都建得出模型")
    func createsModels() throws {
        for (provider, keyName) in [
            (AnthropicProviders.anthropic, "ANTHROPIC_API_KEY"),
            (AnthropicProviders.mixroute, "MIXROUTE_API_KEY"),
        ] {
            let settings = try provider.fields.resolve(
                stored: ["model": "m"], secrets: [keyName: "K"], owner: provider.displayName)
            #expect(try provider.create(settings).model == "m")
        }
    }

    @Test("baseURL 有預設值，不填也能建")
    func hasDefaultBaseUrl() throws {
        let provider = AnthropicProviders.mixroute
        let settings = try provider.fields.resolve(
            stored: [:], secrets: ["MIXROUTE_API_KEY": "K"], owner: "mixroute")
        #expect(settings["baseURL"]?.contains("mixroute") == true)
        #expect(settings["model"]?.isEmpty == false)
    }

    @Test("promptCache 設 off 就不標快取斷點")
    func canDisablePromptCache() throws {
        let model = try AnthropicProviders.makeModel(
            ["baseURL": "https://x", "model": "m", "K": "k", "promptCache": "off"], apiKeyName: "K")
        #expect(!model.promptCache)
    }
}
