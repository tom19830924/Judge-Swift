import Foundation
import Testing

@testable import JudgeKit

/// `/resume` 清單上的時間怎麼顯示。
/// 時區和「現在」都固定住，測試才不會因為跑的時間和機器設定而飄。
@Suite("Agent.timeText")
struct AgentTimeTextTests {
    /// 固定在台北時區的曆法，讓「同一天」的判斷有明確定義
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return calendar
    }()

    /// 台北時間 2026 年的某月某日某時某分
    static func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(
            from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    static func text(_ date: Date, now: Date) -> String {
        Agent.timeText(date, now: now, calendar: calendar)
    }

    @Test("今天顯示時刻")
    func today() {
        let now = Self.date(12, 2, 14, 30)
        #expect(Self.text(Self.date(12, 2, 9, 5), now: now) == "09:05")
        #expect(Self.text(now, now: now) == "14:30")
    }

    /// 中文語系的 .hour() 會輸出「下午 2:05」，那會多吃掉按鈕三個字，
    /// 而且去掉「下午」之後 02:05 和 14:05 分不出來，所以這裡要求 24 小時制
    @Test("今天的時刻是 24 小時制，不帶上午下午")
    func twentyFourHourClock() {
        let now = Self.date(12, 2, 23, 59)
        #expect(Self.text(Self.date(12, 2, 14, 5), now: now) == "14:05")
        #expect(Self.text(Self.date(12, 2, 2, 5), now: now) == "02:05")
    }

    @Test("昨天是 1 天前")
    func yesterday() {
        let now = Self.date(12, 2, 14, 30)
        #expect(Self.text(Self.date(12, 1, 23, 50), now: now) == "1天前")
        #expect(Self.text(Self.date(12, 1, 0, 1), now: now) == "1天前")
    }

    /// 以日曆日為準，不是差幾個 24 小時。
    /// 凌晨看四十分鐘前的對話，說「1天前」才符合「昨晚那段」的直覺。
    @Test("剛過午夜時，昨晚的對話是 1 天前")
    func justAfterMidnight() {
        let now = Self.date(12, 2, 0, 30)
        #expect(Self.text(Self.date(12, 1, 23, 50), now: now) == "1天前")
    }

    /// 單位是 RelativeDateTimeFormatter 自己換的，這裡只是把行為釘住，
    /// 免得哪天改寫成自己算天數時沒發現少了這層
    @Test("超過六天就換成週、月、年")
    func unitsRollUp() {
        let now = Self.date(12, 2, 14, 30)
        #expect(Self.text(Self.date(11, 26, 9, 0), now: now) == "6天前")
        #expect(Self.text(Self.date(11, 25, 9, 0), now: now) == "1週前")
        #expect(Self.text(Self.date(11, 18, 9, 0), now: now) == "2週前")
        #expect(Self.text(Self.date(11, 2, 9, 0), now: now) == "1個月前")
        #expect(Self.text(Self.date(1, 5, 9, 0), now: now) == "10個月前")
    }

    /// 時鐘偏差讓日期落在未來時不會壞掉，會講「之後」
    @Test("未來的日期不會變成負數")
    func future() {
        let now = Self.date(12, 2, 14, 30)
        #expect(Self.text(Self.date(12, 3, 9, 15), now: now) == "1天後")
    }

    /// 這是改短時間格式的理由：舊格式「12/02 上午 11:51」要 14 個字
    @Test("每一種顯示都比舊格式短很多")
    func allFormsAreShort() {
        let now = Self.date(12, 2, 14, 30)
        let samples = [
            Self.date(12, 2, 9, 5), Self.date(12, 1, 9, 5), Self.date(11, 25, 9, 5),
            Self.date(11, 2, 9, 5), Self.date(1, 5, 9, 5),
        ]
        for date in samples {
            #expect(Self.text(date, now: now).count <= 5)
        }
    }
}
