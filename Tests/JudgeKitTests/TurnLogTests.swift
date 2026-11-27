import Foundation
import Foundry
import Testing

@testable import JudgeKit

/// 收集 log 的小盒子。TurnLog 是同步的，用 class 就夠。
final class LineBox: @unchecked Sendable {
    private(set) var lines: [String] = []
    func add(_ line: String) { lines.append(line) }
    var logger: Logger { Logger { self.add($0) } }
}

@Suite("一輪推論的 log")
struct TurnLogTests {
    @Test("開始和結束各一行，結束帶步數、耗時和新 token")
    func marksTurnBoundary() {
        let box = LineBox()
        let log = TurnLog(logger: box.logger, chatID: "42")
        log.start()
        log.finish(steps: 3, elapsed: .milliseconds(8400), newTokens: 6315)
        #expect(box.lines == ["[42] ▶ 推論開始", "[42] ◀ 推論結束  3 步  8.4s  新 6315"])
    }

    @Test("出錯時結束那行講出原因")
    func reportsError() {
        let box = LineBox()
        TurnLog(logger: box.logger, chatID: "42")
            .finish(steps: 2, elapsed: .seconds(4), error: "炸了")
        #expect(box.lines == ["[42] ◀ 推論結束  2 步  4.0s  出錯：炸了"])
    }

    @Test("送出會顯示這次帶了幾則歷史")
    func logsRequest() {
        let box = LineBox()
        TurnLog(logger: box.logger, chatID: "42").request(step: 1, historyCount: 3)
        #expect(box.lines == ["[42] → 步驟  1  送出  歷史 3 則"])
    }

    @Test("回應帶耗時、用量和工具數量")
    func logsResponse() {
        let box = LineBox()
        TurnLog(logger: box.logger, chatID: "42").response(
            step: 1, elapsed: .milliseconds(2400),
            usage: Usage(inputTokens: 1769, outputTokens: 141, cacheReadTokens: 1657), toolCount: 2)
        #expect(box.lines == ["[42] ← 步驟  1  回應    2.4s  輸入   1769  快取   1657  輸出   141  工具 2"])
    }

    @Test("沒有用量或工具時就不顯示那幾欄")
    func omitsMissingFields() {
        let box = LineBox()
        TurnLog(logger: box.logger, chatID: "42").response(
            step: 10, elapsed: .seconds(1), usage: nil, toolCount: 0)
        #expect(box.lines == ["[42] ← 步驟 10  回應    1.0s"])
    }

    @Test("工具行縮排，名稱補齊讓後面的細節對齊")
    func logsTool() {
        let box = LineBox()
        let log = TurnLog(logger: box.logger, chatID: "42")
        log.tool(name: "read_file", summary: "Sources/Foundry/Logger.swift")
        log.tool(name: "run_command", summary: "swift")
        log.tool(name: "nope", summary: nil)
        #expect(
            box.lines == [
                "[42]     工具  read_file     Sources/Foundry/Logger.swift",
                "[42]     工具  run_command   swift",
                "[42]     工具  nope",
            ])
    }
}

@Suite("一輪推論的統計")
struct TurnStatsTests {
    @Test("每步累加新算的 token")
    func accumulates() {
        var stats = TurnStats()
        stats.record(Usage(inputTokens: 100, outputTokens: 20))
        stats.record(Usage(inputTokens: 200, outputTokens: 30, cacheReadTokens: 100))
        #expect(stats.steps == 2)
        #expect(stats.newTokens == 120 + 130)
    }

    @Test("服務商沒回報用量時只算步數")
    func countsStepsWithoutUsage() {
        var stats = TurnStats()
        stats.record(nil)
        #expect(stats.steps == 1)
        #expect(stats.newTokens == 0)
    }
}
