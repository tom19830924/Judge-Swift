import Foundation
import Foundry

/// 一段對話的標題怎麼生出來：從用戶的第一句話截，或請模型取。
///
/// 請模型取名是獨立於對話之外的一次性請求（見 ``request(for:)``），所以這裡只有純邏輯，
/// 組請求、清理回覆都在這個型別裡，方便單獨測試。
enum SessionTitle {
    /// 標題上限，單純避免標題長到難讀。
    ///
    /// 不要把這個數字當成「`/resume` 按鈕放得下的長度」：按鈕顯示得下多少由 Telegram 決定，
    /// 是顯示寬度不是字數（全形吃掉的空間是半形的兩倍），而且桌面版還會隨訊息文字的寬度變動。
    static let maxLength = 40
    /// 送進取名請求的逐字稿上限（字元）。超過只留最後面：對話的近況比開頭更能說明它在講什麼。
    static let transcriptLimit = 20_000

    static let instruction = "你負責幫對話取名稱。只回名稱本身，20 字以內，用繁體中文，不要引號、標點或任何說明。"

    /// 用一段文字當標題：空白壓成單一空格，太長就截掉
    static func from(_ text: String) -> String {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? "（沒有標題）" : collapsed.truncated(max: maxLength)
    }

    /// 請模型取名的請求。刻意不帶對話本身、也不帶工具定義：
    /// Messages API 規定紀錄裡有工具呼叫就一定要附工具定義，而取名這次不該讓模型動工具。
    /// 這個請求和它的回覆都不寫進對話紀錄，否則之後每一輪都要重送這段問答。
    ///
    /// 也不標快取：逐字稿動輒上萬 token，寫進去卻永遠不會再讀到（下次取名時逐字稿又變長了）。
    static func request(for history: [Message]) -> ModelRequest {
        ModelRequest(
            system: instruction,
            messages: [.user("幫這段對話取名稱：\n\n\(transcript(of: history))")],
            cachePrompt: false)
    }

    /// 把對話壓成純文字逐字稿。工具呼叫和結果不帶，取名只需要雙方講過的話。
    static func transcript(of history: [Message]) -> String {
        let lines = history.compactMap { message -> String? in
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return "\(message.role == .user ? "用戶" : "助理")：\(text)"
        }
        let joined = lines.joined(separator: "\n\n")
        guard joined.count > transcriptLimit else { return joined }
        return "…（前面省略）\n\(String(joined.suffix(transcriptLimit)))"
    }

    /// 從模型的回覆取出標題：只要第一行，去掉它愛加的引號和句號。
    /// 清完是空的就回空字串，由呼叫端決定怎麼告訴用戶。
    static func cleaned(_ reply: String) -> String {
        let decorations = CharacterSet(charactersIn: "「」『』\"'“”　。．.")
            .union(.whitespacesAndNewlines)
        guard let line = reply.split(whereSeparator: \.isNewline).first else { return "" }
        let trimmed = line.trimmingCharacters(in: decorations)
        return trimmed.isEmpty ? "" : from(trimmed)
    }
}
