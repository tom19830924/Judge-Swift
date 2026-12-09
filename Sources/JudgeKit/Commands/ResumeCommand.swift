import Foundation
import Foundry

/// /resume：沒帶參數就列出最近的對話讓用戶選，帶編號就直接切過去
struct ResumeCommand: ChatCommand {
    let spec = Command(name: "resume", description: "恢復之前的對話")

    /// 一次列幾段。手機上一列一顆按鈕，太多會刷掉整個畫面。
    static let listSize = 10

    func run(argument: String, context: CommandContext) async {
        let recent: [SessionInfo]
        do {
            recent = try await context.conversations.recent(chatID: context.chatID, limit: Self.listSize)
        } catch {
            await context.reply("讀不到舊的對話：\(error.readableMessage)")
            return
        }
        guard !recent.isEmpty else {
            await context.reply("還沒有可以恢復的對話。")
            return
        }
        guard !argument.isEmpty else {
            await showList(recent, context: context)
            return
        }
        // 編號對應的是「現在」這份清單，跟 /resume 列出來的順序一樣
        guard let number = Int(argument), recent.indices.contains(number - 1) else {
            await context.reply("沒有編號 \(argument) 的對話。打 /resume 看清單。")
            return
        }
        await switchTo(recent[number - 1], context: context)
    }

    /// 按鈕顯示完整標籤，按下去送出的是 `/resume 編號`：callback_data 只有 64 bytes，塞不下標題
    func showList(_ recent: [SessionInfo], context: CommandContext) async {
        let currentID = await context.conversations.current(chatID: context.chatID)?.info.id
        let buttons = recent.enumerated().map { index, info in
            ChoiceButton(
                label: "\(info.id == currentID ? "▶ " : "")\(info.title)・\(Self.timeText(info.updatedAt))",
                payload: "/\(spec.name) \(index + 1)")
        }
        // 這段文字刻意寫長：桌面版 Telegram 會把按鈕壓縮成訊息文字的寬度，
        // 文字比最長的按鈕短時，按鈕就會被從中間省略。順便把 ▶ 的意思講清楚。
        await context.reply(
            "選擇要恢復的對話。▶ 是目前這段，按下其他選項就會切換過去，舊的內容都還在。", buttons: buttons)
    }

    func switchTo(_ info: SessionInfo, context: CommandContext) async {
        guard await context.conversations.current(chatID: context.chatID)?.info.id != info.id else {
            await context.reply("已經在這段了：\(info.title)")
            return
        }
        do {
            let session = try await context.conversations.switchTo(info, chatID: context.chatID)
            // 服務商跟著換成這段對話最後用的那家
            await context.models.follow(session.history, chatID: context.chatID)
            let current = await context.models.current(chatID: context.chatID).label
            await context.reply("已切換到：\(session.label)\n服務商：\(current)")
        } catch {
            await context.reply("讀不到這段對話：\(error.readableMessage)")
        }
    }

    /// 清單上的時間：今天顯示時刻，其他交給系統講「多久以前」。
    ///
    /// 挑對話時要的是「多久以前」而不是確切日期，寫短也是為了按鈕：
    /// 標籤太長時 Telegram 會從中間省略，先被吃掉的正好是標題。
    /// 單位由 ``RelativeDateTimeFormatter`` 自己換（6 天內講天、再來講週、月、年），
    /// 所以這裡不需要自己分級。
    ///
    /// 語系寫死繁中，跟其他訊息一致：這支程式的輸出本來就都是中文，
    /// 不該因為跑在哪台機器上就變成英文。
    ///
    /// `now` 和 `calendar` 有預設值，正式呼叫不用傳；測試傳固定值才跑得穩。
    static func timeText(
        _ date: Date, now: Date = Date(), calendar: Calendar = .current
    ) -> String {
        guard !calendar.isDate(date, inSameDayAs: now) else {
            // 用 24 小時制：中文語系的 .hour() 會帶出「上午 / 下午」，白白佔掉按鈕三個字
            return date.formatted(
                .verbatim(
                    "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                    timeZone: calendar.timeZone, calendar: calendar))
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh-Hant-TW")
        formatter.calendar = calendar
        // 兩邊都對齊到當天零點，講的才是「差幾個日曆日」。直接丟原始時間的話，
        // 昨晚 23:50 在今天下午看會變成「14小時前」，剛過午夜看更會變成「40分鐘前」。
        return formatter.localizedString(
            for: calendar.startOfDay(for: date), relativeTo: calendar.startOfDay(for: now))
    }
}
