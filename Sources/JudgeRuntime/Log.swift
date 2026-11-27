import Foundation
import JudgeCore

/// 輸出 log。格式是「[聊天室] 內容」，方便在 log 裡追同一個對話。
/// 寫法可以替換，測試時改成收進陣列就不會印出來。
public struct Logger: Sendable {
    public var write: @Sendable (String) -> Void

    public init(write: @escaping @Sendable (String) -> Void) {
        self.write = write
    }

    /// 印到 stdout。導到檔案時 stdout 會變成全緩衝，所以每行都 flush，不然看不到即時 log。
    public static let standard = Logger {
        print($0)
        fflush(stdout)
    }
    /// 什麼都不做
    public static let silent = Logger { _ in }

    public func log(_ message: String) {
        write(message)
    }

    public func log(chat chatId: String, _ message: String) {
        write("[\(chatId)] \(message)")
    }
}

/// 這次送進去多少、其中多少從快取讀、多少寫入快取。
/// 「未快取」是這次第一次送、也沒寫進快取的部分；
/// 「新」是這次實際新算的量（輸入扣掉快取讀，再加上輸出），用來看快取有沒有在省錢。
public func usageText(_ usage: Usage) -> String {
    let fresh = usage.inputTokens - usage.cacheReadTokens - usage.cacheWriteTokens
    let uncached = usage.inputTokens - usage.cacheReadTokens + usage.outputTokens
    return
        "用量：輸入 \(usage.inputTokens)（快取讀 \(usage.cacheReadTokens)、寫 \(usage.cacheWriteTokens)、未快取 \(fresh)），"
        + "輸出 \(usage.outputTokens)，新 \(uncached)"
}

/// 秒數，保留一位小數
public func durationText(_ duration: Duration) -> String {
    let seconds = Double(duration.components.seconds)
        + Double(duration.components.attoseconds) / 1e18
    return String(format: "%.1f 秒", seconds)
}
