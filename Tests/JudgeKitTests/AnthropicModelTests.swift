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
        _ transport: FakeTransport, promptCache: Bool = true, thinking: Bool? = nil,
        effort: AnthropicEffort? = nil,
    ) -> AnthropicModel {
        AnthropicModel(
            client: AnthropicClient(
                baseURL: "https://x", apiKey: "K", model: "claude-test",
                transport: transport, retry: .none),
            provider: "mixroute",
            promptCache: promptCache,
            thinking: thinking,
            effort: effort,
        )
    }

    /// 只測翻譯、不送請求時用這個
    var adapter: AnthropicModel { makeModel(FakeTransport(json: successBody)) }

    /// 一則帶推理的回覆，推理的原文裡有簽章
    func reply(provider: String = "mixroute", model: String = "claude-test", raw: Bool = true) -> Message {
        Message(
            role: .assistant,
            content: [.reasoning(Reasoning(id: "rsn_1", text: "先想一下")), .text("好")],
            raw: raw
                ? [
                    ["type": "thinking", "thinking": "先想一下", "signature": "SIG"],
                    ["type": "text", "text": "好"],
                ] : nil,
            provider: provider, model: model)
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
        let wire = adapter.messages(messages, promptCache: true)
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
        let wire = adapter.messages([message], promptCache: true)
        #expect(wire[0].content.map { $0.cacheControl != nil } == [false, true])
    }

    @Test("關掉快取時不會有任何斷點")
    func noCacheMarkers() {
        let wire = adapter.messages(
            [.user("一"), .user("二")], promptCache: false)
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
        let wire = adapter.messages(
            [.user("一"), .assistant("二")], promptCache: false)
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
                .toolCall(ToolCall(id: "c1", name: "read_file", input: ["path": "a.txt"]))))
        #expect(call.type == "tool_use")
        #expect(call.id == "c1")
        #expect(call.name == "read_file")
        #expect(call.input?["path"]?.stringValue == "a.txt")

        let result = try #require(
            AnthropicModel.block(
                .toolResult(ToolResult(callID: "c1", content: "壞了", isError: true))))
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
        #expect(adapter.contentBlock(from: .text("")) == nil)
        #expect(
            adapter.contentBlock(from: AnthropicContentBlock(type: "tool_use", id: "c1")) == nil)
        #expect(adapter.contentBlock(from: AnthropicContentBlock(type: "server_tool_use")) == nil)
    }

    @Test("別家的工具 id 轉成 Anthropic 接受的字元，呼叫和結果轉成同一個")
    func sanitizesForeignToolIDs() {
        #expect(AnthropicModel.toolID("call_abc-123") == "call_abc-123")
        #expect(AnthropicModel.toolID("call|fc.1") == "call_fc_1")
        #expect(AnthropicModel.toolID(String(repeating: "a", count: 80)).count == 64)
        let history = [
            Message.user("嗨"),
            Message(
                role: .assistant, content: [.toolCall(ToolCall(id: "call|1", name: "t"))], provider: "other",
                model: "gpt"),
            Message.toolResults([ToolResult(callID: "call|1", content: "好")]),
        ]
        let wire = adapter.messages(history, promptCache: false)
        #expect(wire[1].content[0].id == "call_1")
        #expect(wire[2].content[0].toolUseID == "call_1")
    }

    @Test("別家留下的空文字塊不送：Anthropic 不接受空的文字")
    func dropsEmptyForeignText() {
        let history = [
            Message.user("嗨"),
            Message(role: .assistant, content: [.text(""), .text("好")], provider: "g", model: "gemini"),
        ]
        #expect(adapter.messages(history, promptCache: false)[1].content.map(\.text) == ["好"])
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

    // MARK: - 推理

    @Test("沒設定時 thinking 和 output_config 都不送，交給模型預設")
    func omitsThinkingByDefault() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeModel(transport).complete(ModelRequest(system: "S", messages: [.user("嗨")]))
        let body = try await transport.requestBody(0)
        #expect(body["thinking"] == nil)
        #expect(body["output_config"] == nil)
    }

    @Test("thinking 開著送 adaptive 加摘要，effort 放在 output_config")
    func sendsAdaptiveThinking() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeModel(transport, thinking: true, effort: .high).complete(
            ModelRequest(system: "S", messages: [.user("嗨")]))
        let body = try await transport.requestBody(0)
        #expect(body["thinking"] == ["type": "adaptive", "display": "summarized"])
        #expect(body["output_config"] == ["effort": "high"])
    }

    @Test("thinking 關掉要明確送 disabled：新模型不送也會推理")
    func sendsDisabledThinking() async throws {
        let transport = FakeTransport(json: successBody)
        _ = try await makeModel(transport, thinking: false).complete(
            ModelRequest(system: "S", messages: [.user("嗨")]))
        #expect(try await transport.requestBody(0)["thinking"] == ["type": "disabled"])
    }

    @Test("回應裡的 thinking 翻成 Reasoning，簽章留在原文裡")
    func parsesThinking() async throws {
        let body = """
            {"content":[{"type":"thinking","thinking":"先想一下","signature":"SIG"},
            {"type":"text","text":"答案"}],"stop_reason":"end_turn","model":"claude-test-20261201"}
            """
        let model = makeModel(FakeTransport(json: body), thinking: true)
        let response = try await model.complete(ModelRequest(system: "S", messages: [.user("嗨")]))
        #expect(response.text == "答案")
        guard case .reasoning(let reasoning) = response.content.first else {
            Issue.record("第一塊應該是推理")
            return
        }
        #expect(reasoning.text == "先想一下")
        #expect(reasoning.id.hasPrefix("rsn_"))
        #expect(response.raw?.count == 2)
        let raw = try #require(response.raw)
        #expect(raw[0]?["signature"] == "SIG")
        #expect(raw[1]?["text"] == "答案")
    }

    @Test("略過的區塊連原文一起略過，原文和內容的位置才對得上")
    func keepsRawAligned() async throws {
        let body = """
            {"content":[{"type":"text","text":""},{"type":"text","text":"答案","citations":null}],
            "stop_reason":"end_turn"}
            """
        let response = try await makeModel(FakeTransport(json: body)).complete(
            ModelRequest(system: "S", messages: [.user("嗨")]))
        #expect(response.content == [.text("答案")])
        #expect(response.raw == [["type": "text", "text": "答案", "citations": nil]])
    }

    @Test("被遮掉的推理收成空的推理，加密內容在原文裡，送回去時原樣帶上")
    func roundTripsRedactedThinking() throws {
        let wire = AnthropicContentBlock(type: "redacted_thinking", data: "ENC")
        #expect(adapter.contentBlock(from: wire) != nil)
        let message = Message(
            role: .assistant, content: [.reasoning(Reasoning(text: "")), .text("好")],
            raw: [["type": "redacted_thinking", "data": "ENC"], ["type": "text", "text": "好"]],
            provider: "mixroute", model: "claude-test")
        let sent = adapter.blocks(of: message)
        #expect(sent[0].type == "redacted_thinking")
        #expect(sent[0].data == "ENC")
    }

    @Test("推理文字是空的也要收：新模型預設不顯示推理，但簽章還是要送回去")
    func keepsEmptyThinking() throws {
        let wire = AnthropicContentBlock(type: "thinking", thinking: "", signature: "SIG")
        guard case .reasoning(let reasoning) = try #require(adapter.contentBlock(from: wire)) else {
            Issue.record("應該是推理")
            return
        }
        #expect(reasoning.text == "")
    }

    @Test("原文裡沒有簽章的推理送不回去，改走通用格式（也就是不送）")
    func skipsUnsignedThinking() {
        #expect(AnthropicModel.replay(["type": "thinking", "thinking": "想想"]) == nil)
        #expect(AnthropicModel.replay(["type": "redacted_thinking"]) == nil)
    }

    @Test("同一個閘道、同一個模型的推理連簽章從原文送回去，不管推理開不開")
    func sendsReasoningBack() async throws {
        let wire = adapter.blocks(of: reply())
        #expect(wire[0].type == "thinking")
        #expect(wire[0].thinking == "先想一下")
        #expect(wire[0].signature == "SIG")

        // 關掉推理時，歷史裡的舊推理照樣送：API 接受，模型也讀得到
        let transport = FakeTransport(json: successBody)
        _ = try await makeModel(transport, thinking: false).complete(
            ModelRequest(system: "S", messages: [.user("嗨"), reply(), .user("再一次")]))
        let sent = try await transport.requestBody(0)
        #expect(sent["messages"]?.arrayValue?[1]["content"]?.arrayValue?[0]["type"] == "thinking")
    }

    @Test("換了閘道或模型，或沒有原文，推理就不送，只送通用的文字")
    func dropsReasoningFromOtherSources() {
        for message in [reply(provider: "anthropic"), reply(model: "claude-other"), reply(raw: false)] {
            let wire = adapter.blocks(of: message)
            #expect(wire.map(\.type) == ["text"])
        }
    }

    @Test("只有推理的訊息，推理送不出去時整則不送，不要留下空 content")
    func dropsMessagesLeftEmpty() {
        let wire = adapter.messages(
            [
                .user("嗨"), Message(role: .assistant, content: [.reasoning(Reasoning(text: "想"))]),
                .user("再一次"),
            ],
            promptCache: false)
        #expect(wire.map(\.role) == [.user, .user])
    }

    @Test("濾掉推理之後，快取斷點改標在剩下的最後一塊")
    func marksCacheAfterDroppingReasoning() {
        let message = Message(role: .user, content: [.text("嗨"), .reasoning(Reasoning(text: "想"))])
        let wire = adapter.messages([message], promptCache: true)
        #expect(wire[0].content.count == 1)
        #expect(wire[0].content[0].cacheControl != nil)
    }
}

@Suite("Anthropic 服務商定義")
struct AnthropicProvidersTests {
    func makeModel(_ stored: Settings) throws -> AnthropicModel {
        let provider = AnthropicProviders.mixroute
        let settings = try provider.fields.resolve(
            stored: stored, secrets: ["MIXROUTE_API_KEY": "K"], owner: "mixroute")
        return try AnthropicProviders.makeModel(
            settings, provider: "mixroute", apiKeyName: "MIXROUTE_API_KEY", owner: "mixroute")
    }

    @Test("推理標的來源就是定義的 id：兩邊寫的字串要一致，不然讀回來永遠對不上")
    func tagsWithDefinitionID() throws {
        for (definition, keyName) in [
            (AnthropicProviders.anthropic, "ANTHROPIC_API_KEY"),
            (AnthropicProviders.mixroute, "MIXROUTE_API_KEY"),
        ] {
            let settings = try definition.fields.resolve(
                stored: ["model": "m"], secrets: [keyName: "K"], owner: definition.displayName)
            let model = try #require(try definition.create(settings) as? AnthropicModel)
            #expect(model.provider == definition.id)
        }
    }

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
        #expect(settings["baseURL"]?.stringValue?.contains("mixroute") == true)
        #expect(settings["model"]?.stringValue?.isEmpty == false)
    }

    @Test("選填的設定沒寫時都不送，promptCache 預設開")
    func optionalDefaults() throws {
        let model = try makeModel([:])
        #expect(model.thinking == nil)
        #expect(model.effort == nil)
        #expect(model.promptCache)
    }

    @Test("thinking、effort、promptCache 從設定檔讀得進來")
    func readsOptionalSettings() throws {
        let model = try makeModel(["thinking": true, "effort": "xhigh", "promptCache": false])
        #expect(model.thinking == true)
        #expect(model.effort == .xhigh)
        #expect(!model.promptCache)
        #expect(try makeModel(["thinking": false]).thinking == false)
    }

    @Test("型別不對直接報錯，講出是哪個欄位")
    func rejectsWrongTypes() {
        do {
            _ = try makeModel(["thinking": "on"])
            Issue.record("應該要丟錯")
        } catch let error as InvalidSetting {
            #expect(error.key == "thinking")
            #expect(error.message.contains("true 或 false"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }

    @Test("effort 打錯字時列出可以填的值")
    func rejectsUnknownEffort() {
        do {
            _ = try makeModel(["effort": "hgih"])
            Issue.record("應該要丟錯")
        } catch let error as InvalidSetting {
            #expect(error.key == "effort")
            #expect(error.message.contains("xhigh"))
            #expect(error.message.contains("hgih"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }

    @Test("設定檔有不認得的 key 就報錯，不要默默丟掉")
    func rejectsUnknownKeys() {
        do {
            _ = try makeModel(["thinkng": true])
            Issue.record("應該要丟錯")
        } catch let error as UnknownSettings {
            #expect(error.keys == ["thinkng"])
            #expect(error.known.contains("thinking"))
            // 機密不列出來：它本來就不該寫在 config.json
            #expect(!error.known.contains("MIXROUTE_API_KEY"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }
}
