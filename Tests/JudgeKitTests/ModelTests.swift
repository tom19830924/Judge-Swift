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

    @Test("推理塊的 JSON 只有通用的部分")
    func roundTripsReasoning() throws {
        let block = ContentBlock.reasoning(Reasoning(id: "rsn_1", text: "先想一下"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = String(decoding: try encoder.encode([block]), as: UTF8.self)
        #expect(json == #"[{"id":"rsn_1","text":"先想一下","type":"reasoning"}]"#)
        #expect(try JSONDecoder().decode([ContentBlock].self, from: Data(json.utf8)) == [block])
    }

    @Test("原文要 provider 和模型都對得上才拿得到")
    func rawOnlyForSameSource() {
        let message = Message(
            role: .assistant, content: [.text("好")], raw: [["type": "text"]], provider: "mixroute",
            model: "claude-opus-5")
        #expect(message.rawBlocks(provider: "mixroute", model: "claude-opus-5") == [["type": "text"]])
        #expect(message.rawBlocks(provider: "anthropic", model: "claude-opus-5") == nil)
        #expect(message.rawBlocks(provider: "mixroute", model: "claude-opus-5-5") == nil)
    }

    @Test("原文跟內容的長度對不上時不給，寧可用通用格式")
    func rawNeedsMatchingLength() {
        let message = Message(
            role: .assistant, content: [.text("一"), .text("二")], raw: [["type": "text"]], provider: "p",
            model: "m")
        #expect(message.rawBlocks(provider: "p", model: "m") == nil)
    }

    @Test("回覆轉成訊息時標上是誰產生的")
    func responseBecomesTaggedMessage() {
        let response = ModelResponse(content: [.text("好")], raw: [["t": 1]], stopReason: .end)
        let message = response.message(from: StubClient(provider: "p", model: "m"))
        #expect(
            message
                == Message(
                    role: .assistant, content: [.text("好")], raw: [["t": 1]], provider: "p", model: "m"))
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

/// 只用來提供 provider 和模型名稱的假用戶端
private struct StubClient: ModelClient {
    var provider: String
    var model: String

    func complete(_ request: ModelRequest) async throws -> ModelResponse {
        ModelResponse(content: [], stopReason: .end)
    }
}
