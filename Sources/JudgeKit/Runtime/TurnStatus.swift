import Foundation
import Foundry

/// 推論期間的進度回報：一則狀態訊息原地更新，讓用戶知道代理人還在前進。
///
/// 只有「正在輸入中」的話，跑十幾步的任務看起來跟當機一樣。改寫同一則訊息而不是每次送新的，
/// 長任務才不會把對話灌爆。
///
/// 時機：送出第一次請求時就送出狀態訊息，之後每步更新一次。
/// 實測真正久的是等模型回應（工具大多一秒內就跑完），所以進度以「第幾步」為單位，
/// 不報工具細節。沒有新動作時每滿 `tick` 更新一次經過時間，證明還活著。
/// 間隔由 ``Agent`` 給，預設值是 ``Agent/statusTick``。
///
/// 推論期間訊息底下掛著停止按鈕（TG 版的 Esc），收尾時跟著移除：
/// 按鈕只在有東西可停的時候存在，語意才清楚。
actor TurnStatus {
    /// 推論期間掛在狀態訊息上的控制按鈕
    static let controls: [ControlAction] = [.stop]

    /// 各段之間的分隔符。emoji 已經說明了狀態，所以不寫「處理中」這類廢話，
    /// 剩下的全是數據，用間隔點排起來比破折號乾淨。
    static let separator = " · "

    private let channel: any Channel
    private let chatID: String
    private let started: ContinuousClock.Instant
    private let logger: Logger
    /// 沒有新動作時多久更新一次經過時間。測試會調短，正式用預設值。
    private let tick: Duration
    /// 第一次 ``record(step:)`` 之後才有
    private var message: StatusMessage?
    /// 目前做到第幾步
    private var step = 0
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

    /// 開始定期更新經過時間。狀態訊息要等第一次請求送出才出現——
    /// 在那之前只隔了幾次資料庫寫入，先送一則「推論開始」會立刻被蓋掉，等於沒顯示過。
    func start() {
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
        guard message != nil else { return await show() }
        await refresh()
    }

    /// 這一輪怎麼收尾的，決定狀態訊息最後長什麼樣
    enum Outcome: Sendable, Equatable {
        /// 模型講完話，正常結束
        case done
        /// 撞到步數上限，沒做完就停了
        case limited
        /// 用戶按了停止，中途停下
        case cancelled
        /// 推論期間收到新訊息，這一輪作廢，由帶著新訊息的那一輪接手
        case interrupted
        case failed(String)

        var headline: String {
            switch self {
            case .done: return "✅ 完成"
            case .limited: return "🚧 已達步數上限"
            case .cancelled: return "⏹ 已中止"
            case .interrupted: return "🔀 收到新訊息，重新推論"
            case .failed: return "⚠️ 出錯了"
            }
        }
    }

    /// 收工：改成結果的樣子留著，用戶才看得出這趟做了多少、花了多久
    func finish(_ outcome: Outcome = .done) async {
        ticker?.cancel()
        ticker = nil
        guard let message else { return }
        self.message = nil
        var line = ([outcome.headline, "\(step) 步", Self.elapsedText(elapsed)])
            .joined(separator: Self.separator)
        if case .failed(let reason) = outcome { line += "\n" + reason.firstLine(max: 80) }
        // 收尾就沒有東西可停了，按鈕一起移掉
        await message.update(line, [])
    }

    private var elapsed: Duration { .now - started }

    /// 送出狀態訊息。送不出去就放棄這一輪的回報，不影響任務本身。
    private func show() async {
        guard message == nil else { return }
        do {
            message = try await channel.sendStatus(
                chatID: chatID, text: text(elapsed: elapsed), controls: Self.controls)
        } catch {
            logger.log(tag: chatID, "送不出狀態訊息：\(error.readableMessage)")
        }
    }

    private func refresh() async {
        guard let message else { return }
        await message.update(text(elapsed: elapsed), Self.controls)
    }

    /// 「⏳ 步驟 3 · 經過 125 秒」。還沒過一秒就改講「開始」：
    /// 那一刻必定是 0 秒，寫出來是廢話，但留個字樣才看得出訊息已經送到。
    func text(elapsed: Duration) -> String {
        let step = "步驟 \(step)"
        guard elapsed.components.seconds > 0 else { return "⏳ 開始" + Self.separator + step }
        return "⏳ " + step + Self.separator + Self.elapsedText(elapsed)
    }

    /// 一律顯示秒數。不換成分鐘有兩個理由：長任務看得出還在前進；
    /// 而且每次更新的文字必定不同，不會撞上 Telegram 的「內容沒變」錯誤。
    static func elapsedText(_ elapsed: Duration) -> String {
        "經過 \(Int(elapsed.components.seconds)) 秒"
    }
}
