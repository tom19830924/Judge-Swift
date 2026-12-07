import Foundation

/// 等模型的期間持續顯示「正在輸入中」。
///
/// 通訊軟體的效果只維持幾秒，所以要定期重送，直到呼叫端把回傳的 Task 取消。
/// 推論和 /rename 取名都要等模型好一陣子，兩邊共用這一份。
struct TypingIndicator: Sendable {
    let channel: any Channel
    /// 多久重送一次。Telegram 的效果只維持幾秒，所以要比那個短。
    let interval: Duration

    /// 開始持續顯示。回傳的 Task 取消就停。
    func start(chatID: String) -> Task<Void, Never> {
        let channel = channel
        let interval = interval
        return Task {
            while !Task.isCancelled {
                try? await channel.typing(chatID: chatID)
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
    }
}
