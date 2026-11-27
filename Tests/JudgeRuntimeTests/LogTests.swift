import Foundation
import Foundry
import JudgeCore
import JudgeTestSupport
import Testing

@testable import JudgeRuntime

/// 把 log 收進陣列，測試時用來檢查輸出了什麼
actor LogCollector {
    private(set) var lines: [String] = []

    nonisolated func logger() -> Logger {
        Logger { line in Task { await self.append(line) } }
    }

    func append(_ line: String) { lines.append(line) }

    /// 等到有符合條件的行出現（log 是非同步寫進來的）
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
    @Test("一輪對話只輸出用量這一行")
    func logsOnlyUsage() async throws {
        let collector = LogCollector()
        let model = FakeModel(
            replies: [
                .response(
                    ModelResponse(
                        text: "好的", stopReason: .end, rawStopReason: "end_turn",
                        usage: Usage(inputTokens: 10, outputTokens: 2)))
            ])
        let agent = Agent(model: model, channel: FakeChannel(), logger: collector.logger()) { "S" }
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "嗨"))
        await agent.drain()

        _ = try await collector.waitForLine(containing: "用量：輸入 10")
        try await collector.settle()
        #expect(await collector.lines.count == 1)
    }

    @Test("服務商沒回報用量時不輸出任何 log")
    func silentWithoutUsage() async throws {
        let collector = LogCollector()
        let agent = Agent(
            model: FakeModel(reply: "好的"), channel: FakeChannel(), logger: collector.logger()) { "S" }
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "嗨"))
        await agent.drain()

        try await collector.settle()
        #expect(await collector.lines.isEmpty)
    }

    @Test("出錯和指令都不輸出 log，只回給用戶")
    func silentOnErrorAndCommand() async throws {
        let collector = LogCollector()
        let channel = FakeChannel()
        let model = FakeModel(replies: [.failure(RuntimeError.message("炸了"))])
        let agent = Agent(model: model, channel: channel, logger: collector.logger()) { "S" }
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "嗨"))
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "/status"))
        await agent.drain()

        try await collector.settle()
        #expect(await collector.lines.isEmpty)
        #expect(await channel.sentTexts[0].contains("炸了"))
    }
}
