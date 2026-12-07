import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("訊息內容")
struct MessageTests {
    @Test("文字塊會接起來，工具呼叫挑得出來")
    func readsBlocks() {
        let message = Message(
            role: .assistant,
            content: [
                .text("先"), .toolCall(ToolCall(id: "c1", name: "t")), .text("後"),
            ])
        #expect(message.text == "先後")
        #expect(message.toolCalls.map(\.id) == ["c1"])
    }

    @Test("工具結果合成一則 user 訊息")
    func buildsToolResults() {
        let message = Message.toolResults([
            ToolResult(callID: "a", content: "1"), ToolResult(callID: "b", content: "2", isError: true),
        ])
        #expect(message.role == .user)
        #expect(message.content.count == 2)
        // 工具結果不是用戶自己打的，不能當歷史的開頭
        #expect(!message.isUserText)
    }

    @Test("只有用戶自己打的訊息能當歷史的開頭")
    func identifiesUserText() {
        #expect(Message.user("嗨").isUserText)
        #expect(!Message.assistant("好").isUserText)
        #expect(!Message.toolResults([ToolResult(callID: "a", content: "1")]).isUserText)
    }

    @Test("訊息編解碼後跟原本一樣")
    func roundTripsCoding() throws {
        let messages: [Message] = [
            .user("嗨"),
            Message(
                role: .assistant,
                content: [.text("查一下"), .toolCall(ToolCall(id: "c1", name: "t", input: ["k": "v"]))]),
            .toolResults([ToolResult(callID: "c1", content: "好了")]),
        ]
        let data = try JSONEncoder().encode(messages)
        #expect(try JSONDecoder().decode([Message].self, from: data) == messages)
    }

    @Test("內容塊存成帶 type 標籤的格式，不是編譯器合成的 _0")
    func encodesTaggedBlocks() throws {
        let blocks: [ContentBlock] = [
            .text("嗨"),
            .toolCall(ToolCall(id: "c1", name: "read_file", input: ["path": "a.txt"])),
            .toolResult(ToolResult(callID: "c1", content: "內容", isError: true)),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = String(decoding: try encoder.encode(blocks), as: UTF8.self)
        #expect(
            json == """
                [{"text":"嗨","type":"text"},\
                {"id":"c1","input":{"path":"a.txt"},"name":"read_file","type":"tool_call"},\
                {"call_id":"c1","content":"內容","is_error":true,"type":"tool_result"}]
                """)
    }

    @Test("可省略的欄位缺了也解得開")
    func decodesWithOptionalFieldsMissing() throws {
        let json = """
            [{"type":"tool_call","id":"c1","name":"t"},\
            {"type":"tool_result","call_id":"c1","content":"好"}]
            """
        let blocks = try JSONDecoder().decode([ContentBlock].self, from: Data(json.utf8))
        #expect(
            blocks == [
                .toolCall(ToolCall(id: "c1", name: "t")),
                .toolResult(ToolResult(callID: "c1", content: "好")),
            ])
    }

    @Test("認不得的 type 會解不開，不會默默當成別的東西")
    func rejectsUnknownType() {
        let json = #"[{"type":"image","source":"…"}]"#
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode([ContentBlock].self, from: Data(json.utf8))
        }
    }

    @Test("推理塊只存通用的部分，專屬資料不進 JSON")
    func roundTripsReasoning() throws {
        let extra = BlockExtra(provider: "mixroute", model: "m", data: ["signature": "SIG"])
        let block = ContentBlock.reasoning(Reasoning(id: "rsn_1", text: "先想一下", extra: extra))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = String(decoding: try encoder.encode([block]), as: UTF8.self)
        #expect(json == #"[{"id":"rsn_1","text":"先想一下","type":"reasoning"}]"#)
        // 讀回來只剩通用部分，專屬資料由 SessionStore 另外掛回去
        #expect(
            try JSONDecoder().decode([ContentBlock].self, from: Data(json.utf8))
                == [.reasoning(Reasoning(id: "rsn_1", text: "先想一下"))])
    }

    @Test("專屬資料要服務商和模型都對得上才能用")
    func extraUsableOnlyForSameSource() {
        let extra = BlockExtra(provider: "mixroute", model: "claude-opus-5", data: [:])
        #expect(extra.usable(provider: "mixroute", model: "claude-opus-5"))
        #expect(!extra.usable(provider: "anthropic", model: "claude-opus-5"))
        #expect(!extra.usable(provider: "mixroute", model: "claude-opus-5-5"))
    }

    @Test("用文字建的回應，空字串不會變成空的文字塊")
    func buildsResponseFromText() {
        #expect(ModelResponse(text: "", stopReason: .end).content.isEmpty)
        #expect(ModelResponse(text: "嗨", stopReason: .end).text == "嗨")
    }

    @Test("請求預設要快取，一次性的請求才自己關掉")
    func cachePromptDefaultsOn() {
        #expect(ModelRequest(system: "S", messages: []).cachePrompt)
        #expect(!ModelRequest(system: "S", messages: [], cachePrompt: false).cachePrompt)
    }
}

@Suite("用量文字")
struct UsageTextTests {
    @Test("輸入、快取、輸出、新的數字靠右對齊")
    func formatsUsage() {
        let usage = Usage(
            inputTokens: 108_798, outputTokens: 229, cacheWriteTokens: 340, cacheReadTokens: 108_456)
        #expect(usage.summary == "輸入 108798  快取 108456  輸出   229  新    571")
    }

    @Test("位數少的補空格，欄位寬度一致")
    func padsShortNumbers() {
        #expect(
            Usage(inputTokens: 100, outputTokens: 20).summary
                == "輸入    100  快取      0  輸出    20  新    120")
    }

    @Test("完全沒命中快取時，新 = 輸入 + 輸出")
    func usageWithoutCache() {
        #expect(Usage(inputTokens: 100, outputTokens: 20).uncachedTokens == 120)
    }
}
