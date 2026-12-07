import AnthropicKit
import Foundation
import Foundry
import HTTPKit
import TestSupport
import Testing

@testable import JudgeKit

@Suite("Anthropic 轉接器")
struct AnthropicModelTests {
    func makeModel(
        _ transport: FakeTransport, promptCache: Bool = true, thinkingBudget: Int? = nil
    ) -> AnthropicModel {
        AnthropicModel(
            client: AnthropicClient(
                baseURL: "https://x", apiKey: "K", model: "claude-test",
                transport: transport, retry: .none),
            promptCache: promptCache,
            thinkingBudget: thinkingBudget,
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
        let wire = AnthropicModel.messages(messages, promptCache: true, keepReasoning: false)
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
        let wire = AnthropicModel.messages([message], promptCache: true, keepReasoning: false)
        #expect(wire[0].content.map { $0.cacheControl != nil } == [false, true])
    }

    @Test("關掉快取時不會有任何斷點")
    func noCacheMarkers() {
        let wire = AnthropicModel.messages(
            [.user("一"), .user("二")], promptCache: false, keepReasoning: false)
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
        let wire = AnthropicModel.messages(
            [.user("一"), .assistant("二")], promptCache: false, keepReasoning: false)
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
    func translatesToolBlocks() throws {
        let call = try #require(
            AnthropicModel.block(
                .toolCall(ToolCall(id: "c1", name: "read_file", input: ["path": "a.txt"])),
                keepReasoning: false))
        #expect(call.type == "tool_use")
        #expect(call.id == "c1")
        #expect(call.name == "read_file")
        #expect(call.input?["path"]?.stringValue == "a.txt")

        let result = try #require(
            AnthropicModel.block(
                .toolResult(ToolResult(callID: "c1", content: "壞了", isError: true)),
                keepReasoning: false))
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

    // MARK: - 延伸思考

    @Test("沒設預算時不送 thinking 欄位")
    func omitsThinkingByDefault() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeModel(transport).complete(ModelRequest(system: "S", messages: [.user("嗨")]))
        #expect(try await transport.requestBody(0)["thinking"] == nil)
    }

    @Test("設了預算就送 thinking 參數")
    func sendsThinkingBudget() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeModel(transport, thinkingBudget: 2048).complete(
            ModelRequest(system: "S", messages: [.user("嗨")]))
        let thinking = try await transport.requestBody(0)["thinking"]
        #expect(thinking?["type"]?.stringValue == "enabled")
        #expect(thinking?["budget_tokens"]?.intValue == 2048)
    }

    @Test("回應裡的 thinking 翻成 Reasoning，簽章收在 state 裡")
    func parsesThinking() async throws {
        let body = """
            {"content":[{"type":"thinking","thinking":"先想一下","signature":"SIG"},
            {"type":"text","text":"答案"}],"stop_reason":"end_turn"}
            """
        let model = makeModel(FakeTransport(json: body), thinkingBudget: 2048)
        let response = try await model.complete(ModelRequest(system: "S", messages: [.user("嗨")]))
        #expect(response.text == "答案")
        guard case .reasoning(let reasoning) = response.content.first else {
            Issue.record("第一塊應該是推理")
            return
        }
        #expect(reasoning.provider == "anthropic")
        #expect(reasoning.text == "先想一下")
        #expect(reasoning.state["signature"]?.stringValue == "SIG")
    }

    @Test("沒有簽章的 thinking 不收：送不回去，留著只是佔位子")
    func skipsUnsignedThinking() {
        let wire = AnthropicContentBlock(type: "thinking", thinking: "想想")
        #expect(AnthropicModel.contentBlock(from: wire) == nil)
    }

    @Test("開著延伸思考時，推理連簽章一起送回去")
    func sendsReasoningBack() throws {
        let reasoning = Reasoning(
            provider: "anthropic", text: "先想一下", state: ["signature": .string("SIG")])
        let wire = try #require(AnthropicModel.block(.reasoning(reasoning), keepReasoning: true))
        #expect(wire.type == "thinking")
        #expect(wire.thinking == "先想一下")
        #expect(wire.signature == "SIG")
    }

    @Test("關掉延伸思考時，歷史裡殘留的推理要濾掉")
    func dropsReasoningWhenDisabled() {
        let reasoning = Reasoning(
            provider: "anthropic", text: "先想一下", state: ["signature": .string("SIG")])
        #expect(AnthropicModel.block(.reasoning(reasoning), keepReasoning: false) == nil)
    }

    @Test("別家產的推理不送回去：簽章只有原廠認得")
    func dropsOtherProvidersReasoning() {
        let reasoning = Reasoning(provider: "openai", text: "想", state: ["id": .string("r1")])
        #expect(AnthropicModel.block(.reasoning(reasoning), keepReasoning: true) == nil)
    }

    @Test("濾掉推理之後，快取斷點改標在剩下的最後一塊")
    func marksCacheAfterDroppingReasoning() {
        let reasoning = Reasoning(provider: "openai", text: "想", state: [:])
        let message = Message(role: .user, content: [.text("嗨"), .reasoning(reasoning)])
        let wire = AnthropicModel.messages([message], promptCache: true, keepReasoning: true)
        #expect(wire[0].content.count == 1)
        #expect(wire[0].content[0].cacheControl != nil)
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

    @Test("沒設 thinking 或設 off 都是關閉")
    func thinkingDefaultsOff() throws {
        #expect(try AnthropicProviders.thinkingBudget(nil, maxTokens: 16_000) == nil)
        #expect(try AnthropicProviders.thinkingBudget("", maxTokens: 16_000) == nil)
        #expect(try AnthropicProviders.thinkingBudget("off", maxTokens: 16_000) == nil)
    }

    @Test("thinking 設成數字就是 token 預算")
    func readsThinkingBudget() throws {
        #expect(try AnthropicProviders.thinkingBudget("4096", maxTokens: 16_000) == 4096)
        let model = try AnthropicProviders.makeModel(
            ["baseURL": "https://x", "model": "m", "K": "k", "thinking": "4096"], apiKeyName: "K")
        #expect(model.thinkingBudget == 4096)
    }

    @Test("thinking 的值不合理時直接報錯，不要默默關掉")
    func rejectsBadThinkingBudget() {
        // 不是數字
        #expect(throws: (any Error).self) {
            try AnthropicProviders.thinkingBudget("yes", maxTokens: 16_000)
        }
        // 低於 API 規定的下限
        #expect(throws: (any Error).self) {
            try AnthropicProviders.thinkingBudget("512", maxTokens: 16_000)
        }
        // 推理也算輸出，預算要小於 maxTokens
        #expect(throws: (any Error).self) {
            try AnthropicProviders.thinkingBudget("16000", maxTokens: 16_000)
        }
    }
}
