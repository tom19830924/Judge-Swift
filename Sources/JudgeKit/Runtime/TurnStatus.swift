import Foundation
import Foundry

/// 推論期間的進度回報：一則狀態訊息原地更新，讓用戶知道代理人還在前進。
///
/// 只有「正在輸入中」的話，跑十幾步的任務看起來跟當機一樣。改寫同一則訊息而不是每次送新的，
/// 長任務才不會把對話灌爆。
///
/// 時機：推論開始 `delay` 之後才送出第一則，所以短對話完全安靜；
/// 之後每滿 `tick` 更新一次經過時間，送出請求和要跑工具時則立刻更新（跑之前就更新，
/// 用戶看到的才是現在正在做的那件事，跟終端機 log 的時機一致）。
/// 兩個間隔由 ``Agent`` 給，預設值是 ``Agent/statusDelay`` 和 ``Agent/statusTick``。
actor TurnStatus {
    /// 等模型回應時顯示的活動名稱。模型卡住時用戶才知道是在等誰。
    static let waitingNote = "等模型回應"

    private let channel: any Channel
    private let chatID: String
    private let started: ContinuousClock.Instant
    private let logger: Logger
    /// 等多久才送出第一則、之後多久更新一次。測試會調短，正式用預設值。
    private let delay: Duration
    private let tick: Duration
    /// 送出後才有，之前的更新只記在 ``latest``
    private var message: StatusMessage?
    /// 最近一次的進度（第幾步、正在做什麼），第一則送出時要帶上
    private var latest: Progress?
    private var ticker: Task<Void, Never>?

    /// 目前做到哪：第幾步、正在做什麼（工具名稱或「等模型回應」）、處理的對象
    struct Progress: Sendable, Equatable {
        var step: Int
        var activity: String?
        var detail: String?
    }

    init(
        channel: any Channel, chatID: String, started: ContinuousClock.Instant = .now,
        delay: Duration, tick: Duration, logger: Logger = .standard,
    ) {
        self.channel = channel
        self.chatID = chatID
        self.started = started
        self.delay = delay
        self.tick = tick
        self.logger = logger
    }

    /// 開始計時。到了 ``delay`` 還沒結束就送出狀態訊息，之後定期更新時間。
    func start() {
        ticker = Task { [weak self, delay, tick] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.show()
            while !Task.isCancelled {
                do { try await Task.sleep(for: tick) } catch { return }
                await self?.refresh()
            }
        }
    }

    /// 送出請求給模型了。一般只等幾秒，但模型卡住時這是唯一看得出在等什麼的線索。
    func waitForModel(step: Int) async {
        await record(step: step, activity: Self.waitingNote)
    }

    /// 要跑工具了。狀態訊息還沒送出就只記下來，等它送出時一起帶上。
    func record(step: Int, activity: String?, detail: String? = nil) async {
        latest = Progress(step: step, activity: activity, detail: detail)
        guard let message else { return }
        await message.update(text(elapsed: elapsed))
    }

    /// 收工：改成完成或出錯的樣子留著，用戶才看得出這趟花了多久。
    /// 從來沒送出狀態訊息（短對話）就什麼都不用做。
    func finish(error: String? = nil) async {
        ticker?.cancel()
        ticker = nil
        guard let message else { return }
        self.message = nil
        let elapsed = elapsed
        await message.update(
            error.map { "⚠️ 出錯了 — \(Self.elapsedText(elapsed))\n\($0.firstLine(max: 80))" }
                ?? "✅ 完成 — \(Self.elapsedText(elapsed))")
    }

    private var elapsed: Duration { .now - started }

    /// 送出第一則狀態訊息。送不出去就放棄這一輪的回報，不影響任務本身。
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

    /// 「⏳ 處理中 — 3 分鐘」加上一行進度，有細節再加一行。還沒回報過任何事就只有第一行。
    ///
    /// 細節自己一行：指令或檔名長度不一，接在活動名稱後面會把那行撐到換行，
    /// 分行之後每一行都是固定的形狀。
    func text(elapsed: Duration) -> String {
        var lines = ["⏳ 處理中 — \(Self.elapsedText(elapsed))"]
        if let latest {
            var line = "第 \(latest.step) 步"
            if let activity = latest.activity { line += "・\(activity)" }
            lines.append(line)
            if let detail = latest.detail, !detail.isEmpty { lines.append(detail) }
        }
        return lines.joined(separator: "\n")
    }

    /// 不足一分鐘顯示秒數，之後只講分鐘：長任務看秒數沒有意義，反而難讀
    static func elapsedText(_ elapsed: Duration) -> String {
        let seconds = Int(elapsed.components.seconds)
        return seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分鐘"
    }
}
