import Foundation

/// 用按鈕做出來的複選清單：每個選項一顆按鈕，點一下在 ☐、☑ 之間切換，選項多就分頁，最後按「完成」。
///
/// Telegram 沒有勾選方塊，這是用 inline 按鈕組出來的。這個型別只管狀態和按鈕長什麼樣子：
/// 呼叫端送出 ``markup``，收到按鈕點擊時把 callback_data 交給 ``handle(_:)``，
/// 狀態變了就用 `editMessageReplyMarkup` 換上新的 ``markup``，同一則訊息原地更新。
///
/// callback_data 用選項的編號而不是選項文字，才不會碰到 64 bytes 的上限。
public struct TelegramChecklist: Sendable, Hashable {
    public let options: [String]
    /// 勾選的順序：第一個勾的排第一。取消勾選就從這裡拿掉
    public private(set) var selected: [Int] = []
    /// 目前在第幾頁，從 0 開始
    public private(set) var page = 0
    public let pageSize: Int
    /// callback_data 的開頭，用來認出是不是這份清單的按鈕
    public let prefix: String
    public let doneLabel: String

    public init(options: [String], pageSize: Int = 8, prefix: String = "#list:", doneLabel: String = "完成") {
        self.options = options
        self.pageSize = max(pageSize, 1)
        self.prefix = prefix
        self.doneLabel = doneLabel
    }

    /// 勾選的選項，照勾選的順序
    public var chosen: [String] { selected.map { options[$0] } }

    public var pageCount: Int { max((options.count + pageSize - 1) / pageSize, 1) }

    /// 按鈕點擊的結果
    public enum Event: Sendable, Hashable {
        /// 勾選或取消了一個選項
        case toggled
        /// 換頁了
        case paged
        /// 按了完成
        case done
    }

    /// 處理一次按鈕點擊。不是這份清單的按鈕、或編號不對時回 nil，什麼都不改
    public mutating func handle(_ data: String) -> Event? {
        guard data.hasPrefix(prefix) else { return nil }
        let body = data.dropFirst(prefix.count)
        if body == "done" { return .done }
        guard let kind = body.first, let number = Int(body.dropFirst()) else { return nil }
        switch kind {
        case "t" where options.indices.contains(number):
            if let index = selected.firstIndex(of: number) {
                selected.remove(at: index)
            } else {
                selected.append(number)
            }
            return .toggled
        case "p" where (0..<pageCount).contains(number):
            page = number
            return .paged
        default:
            return nil
        }
    }

    /// 這一頁的按鈕：每個選項一列，接著是換頁那一列（只有一頁就沒有），最後是完成
    public var markup: InlineKeyboardMarkup {
        let start = page * pageSize
        let end = min(start + pageSize, options.count)
        var rows: [[InlineKeyboardButton]] = (start..<end).map { index in
            let mark = selected.contains(index) ? "☑" : "☐"
            return [
                InlineKeyboardButton(text: "\(mark) \(options[index])", callbackData: "\(prefix)t\(index)")
            ]
        }
        var navigation: [InlineKeyboardButton] = []
        if page > 0 {
            navigation.append(InlineKeyboardButton(text: "◀ 上一頁", callbackData: "\(prefix)p\(page - 1)"))
        }
        if page < pageCount - 1 {
            navigation.append(InlineKeyboardButton(text: "下一頁 ▶", callbackData: "\(prefix)p\(page + 1)"))
        }
        if !navigation.isEmpty { rows.append(navigation) }
        rows.append([InlineKeyboardButton(text: doneLabel, callbackData: "\(prefix)done")])
        return InlineKeyboardMarkup(rows: rows)
    }
}
