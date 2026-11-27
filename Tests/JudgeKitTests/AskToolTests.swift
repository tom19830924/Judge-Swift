import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("ask 工具")
struct AskToolTests {
    /// 記下工具問了什麼，代替真的通訊軟體
    actor Asked {
        var calls: [(text: String, options: [String])] = []
        func add(_ text: String, _ options: [String]) { calls.append((text, options)) }
    }

    func context(_ asked: Asked) -> ToolContext {
        ToolContext(chatID: "1", logger: .silent) { text, options in
            await asked.add(text, options)
        }
    }

    @Test("把問題和選項送給用戶")
    func sendsQuestion() async throws {
        let asked = Asked()
        let output = try await AskTool().run(
            input: ["text": "要開始嗎？", "options": ["是", "否"]], context: context(asked))
        let call = try #require(await asked.calls.first)
        #expect(call.text == "要開始嗎？")
        #expect(call.options == ["是", "否"])
        #expect(!output.isEmpty)
    }

    @Test("問完就結束這一輪")
    func endsTurn() {
        #expect(AskTool().endsTurn)
    }

    @Test("log 顯示問了什麼")
    func summarizesQuestion() {
        #expect(AskTool().summary(input: ["text": "要開始嗎？"]) == "要開始嗎？")
    }

    @Test("沒有選項時報錯")
    func rejectsEmptyOptions() async {
        await #expect(throws: ToolError.self) {
            try await AskTool().run(input: ["text": "問題", "options": []], context: context(Asked()))
        }
    }

    @Test("選項不是字串陣列時報錯")
    func rejectsNonStringOptions() async {
        await #expect(throws: ToolError.self) {
            try await AskTool().run(input: ["text": "問題", "options": [1, 2]], context: context(Asked()))
        }
    }

    @Test("選項超過上限個數時報錯")
    func rejectsTooManyOptions() async {
        let options = JSONValue.array((1...AskTool.maxOptions + 1).map { .string("第\($0)個") })
        await #expect(throws: ToolError.self) {
            try await AskTool().run(
                input: ["text": "問題", "options": options], context: context(Asked()))
        }
    }

    @Test("選項太長時報錯，不靜默截斷")
    func rejectsOverlongOption() async {
        let long = String(repeating: "字", count: 30)
        await #expect(throws: ToolError.self) {
            try await AskTool().run(
                input: ["text": "問題", "options": [.string(long)]], context: context(Asked()))
        }
    }

    @Test("沒有注入問用戶的能力時，呼叫會失敗而不是當掉")
    func failsWithoutChannel() async {
        await #expect(throws: ToolError.self) {
            try await AskTool().run(
                input: ["text": "問題", "options": ["好"]],
                context: ToolContext(chatID: "1", logger: .silent))
        }
    }
}
