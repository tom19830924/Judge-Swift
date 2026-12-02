import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

@Suite("推論期間的進度回報")
struct TurnStatusTests {
    /// 測試不等真的 15 秒，間隔調到毫秒級
    func makeStatus(
        channel: FakeChannel, started: ContinuousClock.Instant = .now,
        delay: Duration = .milliseconds(10), tick: Duration = .milliseconds(10),
    ) -> TurnStatus {
        TurnStatus(
            channel: channel, chatID: "1", started: started, delay: delay, tick: tick,
            logger: .silent)
    }

    @Test("推論很快結束時完全不送狀態訊息")
    func staysSilentForShortTurns() async throws {
        let channel = FakeChannel()
        // 延遲設得比這一輪長，等於推論在狀態訊息送出前就結束了
        let status = makeStatus(channel: channel, delay: .seconds(30))
        await status.start()
        await status.finish()
        #expect(await channel.statuses.isEmpty)
    }

    @Test("推論超過設定的時間就送出狀態訊息")
    func sendsStatusAfterDelay() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        try await waitUntil { await channel.statuses.count == 1 }
        await status.finish()
        #expect(await channel.statuses.first?.first?.hasPrefix("⏳ 處理中") == true)
    }

    @Test("全程只用一則訊息，不會每次都送新的")
    func reusesTheSameMessage() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        try await waitUntil { await channel.statuses.count == 1 }
        await status.record(step: 2, activity: "read_file")
        await status.record(step: 3, activity: "run_command")
        await status.finish()

        #expect(await channel.statuses.count == 1)
        // 同一則訊息被改寫了好幾次
        #expect(await channel.statuses[0].count >= 4)
    }

    @Test("回報工具時立刻更新，帶上步數和工具名稱")
    func updatesWhenToolStarts() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        try await waitUntil { await channel.statuses.count == 1 }
        await status.record(step: 7, activity: "run_command")

        let latest = try #require(await channel.finalStatuses.first)
        #expect(latest.contains("第 7 步"))
        #expect(latest.contains("run_command"))
        await status.finish()
    }

    @Test("工具的細節自己一行，接在工具名下面")
    func showsToolDetailOnItsOwnLine() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        try await waitUntil { await channel.statuses.count == 1 }
        await status.record(step: 3, activity: "run_command", detail: "swift test …")

        let latest = try #require(await channel.finalStatuses.first)
        #expect(latest.hasSuffix("第 3 步・run_command\nswift test …"))
        await status.finish()
    }

    @Test("沒有細節時不會多出空白行")
    func omitsEmptyDetail() async throws {
        let status = makeStatus(channel: FakeChannel())
        await status.record(step: 2, activity: "ask", detail: "")
        #expect(await status.text(elapsed: .seconds(5)) == "⏳ 處理中 — 5 秒\n第 2 步・ask")
    }

    @Test("送出請求給模型時顯示在等回應")
    func reportsWaitingForModel() async throws {
        let status = makeStatus(channel: FakeChannel())
        await status.waitForModel(step: 46)
        #expect(
            await status.text(elapsed: .seconds(5))
                == "⏳ 處理中 — 5 秒\n第 46 步・\(TurnStatus.waitingNote)")
    }

    @Test("狀態訊息送出前回報過的工具，會在第一則就帶上")
    func carriesProgressRecordedBeforeFirstSend() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel, delay: .milliseconds(50))
        await status.start()
        // 還沒到送出的時間就先跑完一個工具
        await status.record(step: 2, activity: "read_file")
        try await waitUntil { await channel.statuses.count == 1 }
        await status.finish()

        let first = try #require(await channel.statuses.first?.first)
        #expect(first.contains("第 2 步"))
        #expect(first.contains("read_file"))
    }

    @Test("做完之後改成完成，留下這趟花了多久")
    func marksCompletion() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        try await waitUntil { await channel.statuses.count == 1 }
        await status.finish()
        #expect(await channel.finalStatuses.first?.hasPrefix("✅ 完成") == true)
    }

    @Test("出錯時改成出錯，不會留下永遠在處理中的訊息")
    func marksFailure() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        try await waitUntil { await channel.statuses.count == 1 }
        await status.finish(error: "連不上模型")

        let latest = try #require(await channel.finalStatuses.first)
        #expect(latest.hasPrefix("⚠️ 出錯了"))
        #expect(latest.contains("連不上模型"))
    }

    @Test("送不出狀態訊息時不影響推論")
    func survivesSendFailure() async throws {
        let channel = FailingStatusChannel()
        let status = TurnStatus(
            channel: channel, chatID: "1", delay: .milliseconds(10), tick: .milliseconds(10),
            logger: .silent)
        await status.start()
        try await Task.sleep(for: .milliseconds(50))
        // 送不出去也要能正常收工，不會卡住或爆掉
        await status.finish()
    }

    @Test("不足一分鐘顯示秒數，超過就只講分鐘")
    func formatsElapsedTime() {
        #expect(TurnStatus.elapsedText(.seconds(15)) == "15 秒")
        #expect(TurnStatus.elapsedText(.seconds(59)) == "59 秒")
        #expect(TurnStatus.elapsedText(.seconds(60)) == "1 分鐘")
        #expect(TurnStatus.elapsedText(.seconds(185)) == "3 分鐘")
    }

    @Test("還沒跑過工具時只顯示時間這一行")
    func showsOnlyElapsedBeforeAnyTool() async throws {
        let status = makeStatus(channel: FakeChannel())
        #expect(await status.text(elapsed: .seconds(20)) == "⏳ 處理中 — 20 秒")
    }

    @Test("換到下一件事時，上一件的細節不會留著")
    func clearsPreviousDetail() async throws {
        let status = makeStatus(channel: FakeChannel())
        await status.record(step: 1, activity: "run_command", detail: "swift test")
        await status.waitForModel(step: 2)
        #expect(
            await status.text(elapsed: .seconds(5))
                == "⏳ 處理中 — 5 秒\n第 2 步・\(TurnStatus.waitingNote)")
    }
}

/// 送狀態訊息一定失敗的通訊軟體，驗證失敗不會影響推論
private struct FailingStatusChannel: Channel {
    func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws {}
    func send(chatID: String, text: String, buttons: [ChoiceButton]) async throws {}
    func sendStatus(chatID: String, text: String) async throws -> StatusMessage {
        throw ToolError.failed("送不出去")
    }
}
