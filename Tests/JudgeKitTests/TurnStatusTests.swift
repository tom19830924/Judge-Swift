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

    @Test("推論一開始就送出狀態訊息")
    func sendsStatusImmediately() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        #expect(await channel.statuses.count == 1)
        // 還沒送出第一次請求，中間那段講「推論開始」
        #expect(await channel.statuses.first?.first?.contains(TurnStatus.startNote) == true)
        await status.finish()
    }

    @Test("全程只用一則訊息，不會每次都送新的")
    func reusesTheSameMessage() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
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
        await status.record(step: 7)

        #expect(await channel.finalStatuses.first?.contains("步驟 7") == true)
        await status.finish()
    }

    @Test("沒有新動作時也會定期更新經過時間，證明還活著")
    func refreshesOverTime() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        try await waitUntil { await channel.statuses.first?.count ?? 0 >= 3 }
        await status.finish()
    }

    @Test("做完之後改成完成，留下這趟花了多久")
    func marksCompletion() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        await status.finish()

        let latest = try #require(await channel.finalStatuses.first)
        #expect(latest.hasPrefix("✅ 完成 — \(TurnStatus.finishNote) — "))
    }

    @Test("出錯時改成出錯，不會留下永遠在處理中的訊息")
    func marksFailure() async throws {
        let channel = FakeChannel()
        let status = makeStatus(channel: channel)
        await status.start()
        await status.finish(error: "連不上模型")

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
        await status.record(step: 2)
        // 送不出去也要能正常收工，不會卡住或爆掉
        await status.finish()
    }

    @Test("時間一律顯示秒數，每次更新的文字才不會重複")
    func formatsElapsedTime() {
        #expect(TurnStatus.elapsedText(.seconds(15)) == "15 秒")
        #expect(TurnStatus.elapsedText(.seconds(59)) == "59 秒")
        #expect(TurnStatus.elapsedText(.seconds(60)) == "60 秒")
        #expect(TurnStatus.elapsedText(.seconds(185)) == "185 秒")
    }

    @Test("處理中的文字是「狀態 — 做到哪 — 多久」三段")
    func formatsStatusText() async throws {
        let status = makeStatus(channel: FakeChannel())
        // 還沒送出第一次請求時不寫時間：那一刻必定是 0 秒
        #expect(await status.text(elapsed: .seconds(20)) == "⏳ 處理中 — 推論開始")
        await status.record(step: 3)
        #expect(await status.text(elapsed: .seconds(125)) == "⏳ 處理中 — 步驟 3 — 125 秒")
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
