import Foundation
import Foundry
import JudgeKit
import TestSupport
import Testing

@testable import JudgeKit

/// 把 log 收進陣列，測試時用來檢查輸出了什麼。
///
/// 真正的 Logger 是同步寫出的，所以這裡也用鎖同步收集，順序才跟實際輸出一致。
final class LogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [String] = []

    func logger() -> Logger {
        Logger { line in self.append(line) }
    }

    func append(_ line: String) { lock.withLock { collected.append(line) } }

    var lines: [String] { lock.withLock { collected } }

    /// 等到有符合條件的行出現（處理是在別的 Task 裡跑的）
    @discardableResult
    func waitForLine(containing text: String) async throws -> String {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let line = lines.first(where: { $0.contains(text) }) { return line }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("等不到包含「\(text)」的 log，目前有：\(lines)")
        return ""
    }

    /// 等一小段時間，確認沒有多餘的 log
    func settle() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }
}

@Suite("Agent 的 log 輸出")
struct LogTests {
    @Test("一輪對話輸出開始、送出、回應、結束")
    func logsTurn() async throws {
        let collector = LogCollector()
        let model = FakeModel(
            replies: [
                .response(
                    ModelResponse(
                        text: "好的", stopReason: .end, rawStopReason: "end_turn",
                        usage: Usage(inputTokens: 10, outputTokens: 2)))
            ])
        let agent = Agent(
            model: model, channel: FakeChannel(), store: try await SessionStore(path: ":memory:"),
            logger: collector.logger()
        ) { "S" }
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "嗨"))
        await agent.drain()

        _ = try await collector.waitForLine(containing: "◀ 推論結束")
        try await collector.settle()
        let lines = collector.lines
        #expect(lines.count == 4)
        #expect(lines[0] == "[1] ▶ 推論開始")
        #expect(lines[1].contains("→ 步驟  1  送出  歷史 1 則"))
        #expect(lines[2].contains("輸入     10  快取      0  輸出     2"))
        #expect(lines[3].contains("1 步"))
        // 沒命中快取，整輪新算的就是輸入加輸出
        #expect(lines[3].contains("新 12"))
    }

    @Test("服務商沒回報用量時，回應那行不帶 token 欄位")
    func omitsUsage() async throws {
        let collector = LogCollector()
        let agent = Agent(
            model: FakeModel(reply: "好的"), channel: FakeChannel(),
            store: try await SessionStore(path: ":memory:"), logger: collector.logger()
        ) { "S" }
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "嗨"))
        await agent.drain()

        let line = try await collector.waitForLine(containing: "← 步驟")
        #expect(!line.contains("輸入"))
    }

    @Test("工具行印出名稱和工具自己給的摘要")
    func logsTools() async throws {
        let collector = LogCollector()
        let model = FakeModel(replies: [.toolCall("fake_tool", ["value": "細節"]), .text("好")])
        let agent = Agent(
            model: model, channel: FakeChannel(), store: try await SessionStore(path: ":memory:"),
            tools: [FakeTool()], logger: collector.logger()
        ) { "S" }
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "嗨"))
        await agent.drain()

        let line = try await collector.waitForLine(containing: "工具  fake_tool")
        #expect(line.hasSuffix("細節"))
        // 兩步：第一步要工具，第二步才講話
        _ = try await collector.waitForLine(containing: "→ 步驟  2")
    }

    @Test("出錯時結束那行講出原因，指令完全不印 log")
    func logsErrorAndSkipsCommand() async throws {
        let collector = LogCollector()
        let channel = FakeChannel()
        let model = FakeModel(replies: [.failure(RuntimeError.message("炸了"))])
        let agent = Agent(
            model: model, channel: channel, store: try await SessionStore(path: ":memory:"),
            logger: collector.logger()
        ) { "S" }
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "嗨"))
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "/status"))
        await agent.drain()

        _ = try await collector.waitForLine(containing: "出錯：炸了")
        try await collector.settle()
        // 開始、送出、結束三行，指令不產生任何 log
        #expect(collector.lines.count == 3)
        #expect(await channel.sentTexts[0].contains("炸了"))
    }
}
