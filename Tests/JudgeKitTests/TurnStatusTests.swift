import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

@Suite("推論期間的進度回報")
struct TurnStatusTests {
    /// 測試不等真的一分鐘，間隔調到毫秒級
    func makeStatus(
        channel: FakeChannel, started: ContinuousClock.Instant = .now,
        tick: Duration = .milliseconds(10),
    ) -> TurnStatus {
        TurnStatus(channel: channel, chatID: "1", started: started, tick: tick, logger: .silent)
    }

    @Test("第一次送出請求時才送狀態訊息，而且不寫時間")
    func sendsStatusOnFirstStep() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        // 還沒送出請求之前不打擾用戶
        #expect(await channel.statuses.isEmpty)

        await status.record(step: 1)
        #expect(await channel.statuses.count == 1)
        #expect(await channel.statuses.first?.first == "⏳ 開始 · 步驟 1")
        await status.finish()
    }

    @Test("全程只用一則訊息，不會每次都送新的")
    func reusesTheSameMessage() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        await status.record(step: 1)
        await status.record(step: 2)
        await status.record(step: 3)
        await status.finish()

        #expect(await channel.statuses.count == 1)
        // 同一則訊息被改寫了好幾次
        #expect(await channel.statuses[0].count >= 4)
    }

    @Test("每步送出請求時更新成那一步")
    func updatesPerStep() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        await status.record(step: 1)
        await status.record(step: 7)

        #expect(await channel.finalStatuses.first?.contains("步驟 7") == true)
        await status.finish()
    }

    @Test("沒有新動作時也會定期更新經過時間，證明還活著")
    func refreshesOverTime() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        await status.record(step: 1)
        try await waitUntil { await channel.statuses.first?.count ?? 0 >= 3 }
        await status.finish()
    }

    @Test("撞到步數上限時講清楚，不會假裝做完了")
    func marksLimit() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        await status.record(step: 3)
        await status.finish(.limited)

        #expect(await channel.finalStatuses.first == "🚧 已達步數上限 · 3 步 · 經過 0 秒")
    }

    @Test("做完之後改成完成，留下這趟花了多久")
    func marksCompletion() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        await status.record(step: 1)
        await status.finish()

        let latest = try #require(await channel.finalStatuses.first)
        // 收工那行講總共跑了幾步，比「推論結束」有資訊量
        #expect(latest == "✅ 完成 · 1 步 · 經過 0 秒")
    }

    @Test("一步都還沒跑就結束時，不留下任何狀態訊息")
    func staysSilentWithoutAnyStep() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        await status.finish()
        #expect(await channel.statuses.isEmpty)
    }

    @Test("出錯時改成出錯，不會留下永遠在處理中的訊息")
    func marksFailure() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        await status.record(step: 1)
        await status.finish(.failed("連不上模型"))

        let latest = try #require(await channel.finalStatuses.first)
        #expect(latest.hasPrefix("⚠️ 出錯了"))
        #expect(latest.contains("連不上模型"))
    }

    @Test("送不出狀態訊息時不影響推論")
    func survivesSendFailure() async throws {
        let channel = FailingStatusChannel()
        let status = TurnStatus(
            channel: channel, chatID: "1", tick: .milliseconds(10), logger: .silent)
        await status.start()
        await status.record(step: 1)
        await status.record(step: 2)
        // 送不出去也要能正常收工，不會卡住或爆掉
        await status.finish()
    }

    @Test("時間一律顯示秒數，每次更新的文字才不會重複")
    func formatsElapsedTime() {
        #expect(TurnStatus.elapsedText(.seconds(15)) == "經過 15 秒")
        #expect(TurnStatus.elapsedText(.seconds(59)) == "經過 59 秒")
        #expect(TurnStatus.elapsedText(.seconds(60)) == "經過 60 秒")
        #expect(TurnStatus.elapsedText(.seconds(185)) == "經過 185 秒")
    }

    @Test("有插話在等時多一行回報收到了，沒有就不顯示")
    func showsWaitingInterjections() async throws {
        let status = makeStatus(channel: FakeChannel())
        await status.record(step: 2)
        #expect(await status.text(elapsed: .seconds(5), waiting: 0) == "⏳ 步驟 2 · 經過 5 秒")
        #expect(
            await status.text(elapsed: .seconds(5), waiting: 2)
                == "⏳ 步驟 2 · 經過 5 秒\n📝 收到 2 則補充，下一步會看到")
        await status.finish()
    }

    @Test("還沒過一秒就改講「開始」，之後才換成經過時間")
    func omitsZeroSeconds() async throws {
        let status = makeStatus(channel: FakeChannel())
        await status.record(step: 1)
        #expect(await status.text(elapsed: .milliseconds(300)) == "⏳ 開始 · 步驟 1")
        #expect(await status.text(elapsed: .seconds(125)) == "⏳ 步驟 1 · 經過 125 秒")
    }
}

/// 送狀態訊息一定失敗的通訊軟體，驗證失敗不會影響推論
private struct FailingStatusChannel: Channel {
    func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws {}
    func send(chatID: String, text: String, buttons: [ChoiceButton]) async throws {}
    func sendStatus(
        chatID: String, text: String, controls: [ControlAction]
    ) async throws -> StatusMessage {
        throw ToolError.failed("送不出去")
    }
}
