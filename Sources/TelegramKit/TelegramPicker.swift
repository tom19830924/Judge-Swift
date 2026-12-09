import Foundation

/// 用按鈕做出來的單選清單：每個選項一顆按鈕，按一下就選定；選項多就分頁。
///
/// 跟 ``TelegramChecklist`` 一樣只管狀態和按鈕長什麼樣子：呼叫端送出 ``markup``，
/// 收到按鈕點擊時把 callback_data 交給 ``handle(_:)``，換頁時用 `editMessageText`
/// 或 `editMessageReplyMarkup` 換上新的 ``markup``，同一則訊息原地更新。
///
/// callback_data 用選項的編號而不是選項文字，才不會碰到 64 bytes 的上限。
public struct TelegramPicker: Sendable, Hashable {
    public let options: [String]
    /// 目前在第幾頁，從 0 開始
    public private(set) var page = 0
    public let pageSize: Int
    /// callback_data 的開頭，用來認出是不是這份清單的按鈕
    public let prefix: String
    /// 前面標上 ▶ 的選項，例如現在用的那一個
    public let marked: String?

    public init(options: [String], pageSize: Int = 8, prefix: String = "#pick:", marked: String? = nil) {
        self.options = options
        self.pageSize = max(pageSize, 1)
        self.prefix = prefix
        self.marked = marked
        // 標記的選項在後面的頁時，一打開就停在那一頁
        if let marked, let index = options.firstIndex(of: marked) { page = index / self.pageSize }
    }

    public var pageCount: Int { max((options.count + pageSize - 1) / pageSize, 1) }

    /// 按鈕點擊的結果
    public enum Event: Sendable, Hashable {
        /// 選定了一個選項
        case chosen(String)
        /// 換頁了
        case paged
    }

    /// 處理一次按鈕點擊。不是這份清單的按鈕、或編號不對時回 nil，什麼都不改
    public mutating func handle(_ data: String) -> Event? {
        guard data.hasPrefix(prefix) else { return nil }
        let body = data.dropFirst(prefix.count)
        guard let kind = body.first, let number = Int(body.dropFirst()) else { return nil }
        switch kind {
        case "c" where options.indices.contains(number):
            return .chosen(options[number])
        case "p" where (0..<pageCount).contains(number):
            page = number
            return .paged
        default:
            return nil
        }
    }

    /// 這一頁的按鈕：每個選項一列，最後是換頁那一列（只有一頁就沒有）
    public var markup: InlineKeyboardMarkup {
        let start = page * pageSize
        let end = min(start + pageSize, options.count)
        var rows: [[InlineKeyboardButton]] = (start..<end).map { index in
            let label = options[index] == marked ? "▶ \(options[index])" : options[index]
            return [InlineKeyboardButton(text: label, callbackData: "\(prefix)c\(index)")]
        }
        var navigation: [InlineKeyboardButton] = []
        if page > 0 {
            navigation.append(InlineKeyboardButton(text: "◀ 上一頁", callbackData: "\(prefix)p\(page - 1)"))
        }
        if page < pageCount - 1 {
            navigation.append(InlineKeyboardButton(text: "下一頁 ▶", callbackData: "\(prefix)p\(page + 1)"))
        }
        if !navigation.isEmpty { rows.append(navigation) }
        return InlineKeyboardMarkup(rows: rows)
    }
}
