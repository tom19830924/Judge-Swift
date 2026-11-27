import Foundation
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
}

@Suite("log 輸出")
struct LogTests {
    @Test("用量格式：輸入、快取讀寫、未快取、輸出、新")
    func formatsUsage() {
        let usage = Usage(
            inputTokens: 108_798, outputTokens: 229, cacheWriteTokens: 340, cacheReadTokens: 108_456)
        #expect(
            usageText(usage)
                == "用量：輸入 108798（快取讀 108456、寫 340、未快取 2），輸出 229，新 571")
    }

    @Test("完全沒命中快取時，新 = 輸入 + 輸出")
    func usageWithoutCache() {
        let usage = Usage(inputTokens: 100, outputTokens: 20)
        #expect(usageText(usage) == "用量：輸入 100（快取讀 0、寫 0、未快取 100），輸出 20，新 120")
    }

    @Test("秒數保留一位小數")
    func formatsDuration() {
        #expect(durationText(.milliseconds(1234)) == "1.2 秒")
        #expect(durationText(.seconds(3)) == "3.0 秒")
    }

    @Test("log 前面帶上聊天室 ID")
    func prefixesChatId() async throws {
        let collector = LogCollector()
        collector.logger().log(chat: "793765384", "收到訊息")
        #expect(try await collector.waitForLine(containing: "收到訊息") == "[793765384] 收到訊息")
    }

    @Test("一輪對話會記下收到、用量、回覆")
    func logsOneTurn() async throws {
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

        _ = try await collector.waitForLine(containing: "收到訊息（1 字），上下文 1 則")
        _ = try await collector.waitForLine(containing: "用量：輸入 10")
        _ = try await collector.waitForLine(containing: "回覆 2 字，花")
    }

    @Test("出錯時記下原因")
    func logsError() async throws {
        let collector = LogCollector()
        let model = FakeModel(replies: [.failure(RuntimeError.message("炸了"))])
        let agent = Agent(model: model, channel: FakeChannel(), logger: collector.logger()) { "S" }
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "嗨"))
        await agent.drain()

        _ = try await collector.waitForLine(containing: "處理失敗：炸了")
    }

    @Test("模型沒回內容時記下 stop_reason")
    func logsEmptyResponse() async throws {
        let collector = LogCollector()
        let model = FakeModel(
            replies: [
                .response(ModelResponse(text: "", stopReason: .maxTokens, rawStopReason: "max_tokens"))
            ])
        let agent = Agent(model: model, channel: FakeChannel(), logger: collector.logger()) { "S" }
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "嗨"))
        await agent.drain()

        _ = try await collector.waitForLine(containing: "stop_reason: max_tokens")
    }

    @Test("指令也會記錄")
    func logsCommand() async throws {
        let collector = LogCollector()
        let agent = Agent(
            model: FakeModel(replies: []), channel: FakeChannel(), logger: collector.logger()) { "S" }
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "/status"))
        await agent.drain()

        #expect(try await collector.waitForLine(containing: "指令") == "[1] 指令 /status")
    }
}
