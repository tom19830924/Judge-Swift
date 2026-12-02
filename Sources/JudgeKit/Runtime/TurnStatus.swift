import Foundation
import Foundry

/// 推論期間的進度回報：一則狀態訊息原地更新，讓用戶知道代理人還在前進。
///
/// 只有「正在輸入中」的話，跑十幾步的任務看起來跟當機一樣。改寫同一則訊息而不是每次送新的，
/// 長任務才不會把對話灌爆。
///
/// 時機：推論一開始就送出，所以用戶立刻知道訊息收到了；之後每步送出請求時更新一次。
/// 實測真正久的是等模型回應（工具大多一秒內就跑完），所以進度以「第幾步」為單位，
/// 不報工具細節。沒有新動作時每滿 `tick` 更新一次經過時間，證明還活著。
/// 間隔由 ``Agent`` 給，預設值是 ``Agent/statusTick``。
actor TurnStatus {
    /// 還沒送出第一次請求時顯示的狀態
    static let startNote = "推論開始"
    /// 收工時接在「✅ 完成」後面的字
    static let finishNote = "推論結束"

    private let channel: any Channel
    private let chatID: String
    private let started: ContinuousClock.Instant
    private let logger: Logger
    /// 沒有新動作時多久更新一次經過時間。測試會調短，正式用預設值。
    private let tick: Duration
    /// 送出後才有，之前的更新只記在 ``step``
    private var message: StatusMessage?
    /// 目前做到第幾步。還沒送出第一次請求時是 nil。
    private var step: Int?
    private var ticker: Task<Void, Never>?

    init(
        channel: any Channel, chatID: String, started: ContinuousClock.Instant = .now,
        tick: Duration, logger: Logger = .standard,
    ) {
        self.channel = channel
        self.chatID = chatID
        self.started = started
        self.tick = tick
        self.logger = logger
    }

    /// 送出狀態訊息並開始計時，之後定期更新經過時間
    func start() async {
        await show()
        ticker = Task { [weak self, tick] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: tick) } catch { return }
                await self?.refresh()
            }
        }
    }

    /// 送出請求給模型了。卡住的多半是這一段，所以每步都更新。
    func record(step: Int) async {
        self.step = step
        await refresh()
    }

    /// 收工：改成完成或出錯的樣子留著，用戶才看得出這趟花了多久
    func finish(error: String? = nil) async {
        ticker?.cancel()
        ticker = nil
        guard let message else { return }
        self.message = nil
        let elapsed = elapsed
        await message.update(
            error.map { "⚠️ 出錯了 — \(Self.elapsedText(elapsed))\n\($0.firstLine(max: 80))" }
                ?? "✅ 完成 — \(Self.finishNote) — \(Self.elapsedText(elapsed))")
    }

    private var elapsed: Duration { .now - started }

    /// 送出狀態訊息。送不出去就放棄這一輪的回報，不影響任務本身。
    private func show() async {
        guard message == nil else { return }
        do {
            message = try await channel.sendStatus(chatID: chatID, text: text(elapsed: elapsed))
        } catch {
            logger.log(tag: chatID, "送不出狀態訊息：\(error.readableMessage)")
        }
    }

    private func refresh() async {
        guard let message else { return }
        await message.update(text(elapsed: elapsed))
    }

    /// 「⏳ 處理中 — 步驟 3 — 2 分鐘」。
    /// 還沒送出第一次請求時只有「⏳ 處理中 — 推論開始」：那一刻必定是 0 秒，寫出來是廢話。
    func text(elapsed: Duration) -> String {
        guard let step else { return "⏳ 處理中 — \(Self.startNote)" }
        return "⏳ 處理中 — 步驟 \(step) — \(Self.elapsedText(elapsed))"
    }

    /// 不足一分鐘顯示秒數，之後只講分鐘：長任務看秒數沒有意義，反而難讀
    static func elapsedText(_ elapsed: Duration) -> String {
        let seconds = Int(elapsed.components.seconds)
        return seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分鐘"
    }
}
