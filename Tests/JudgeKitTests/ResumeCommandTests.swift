import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

@Suite("/resume")
struct ResumeCommandTests {
    func makeAgent(model: FakeModel, channel: FakeChannel, store: SessionStore) -> Agent {
        Agent(model: model, channel: channel, store: store, logger: .silent) { "系統提示" }
    }

    func send(_ agent: Agent, _ text: String) async {
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: text))
        await agent.drain()
    }

    @Test("/resume 列出最近的對話，按鈕顯示標題、按下去送出編號")
    func resumeListsSessions() async throws {
        // 清單照最後活動時間排序，所以兩段要有先後之分
        let clock = StepClock()
        let store = try await SessionStore(path: ":memory:", now: clock.read)
        let model = FakeModel(replies: [.text("一"), .text("二")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "甲")
        await send(agent, "/new")
        clock.advance(60)
        await send(agent, "乙")
        await send(agent, "/resume")

        let buttons = try #require(await channel.sentButtons.last)
        #expect(buttons.map(\.payload) == ["/resume 1", "/resume 2"])
        // 目前在「乙」這段，清單上要標出來
        #expect(buttons[0].label.hasPrefix("▶ 乙"))
        #expect(buttons[1].label.hasPrefix("甲"))
    }

    @Test("/resume 編號切回舊的對話，上下文跟著回來")
    func resumeSwitchesBack() async throws {
        let clock = StepClock()
        let store = try await SessionStore(path: ":memory:", now: clock.read)
        let model = FakeModel(replies: [.text("一"), .text("二"), .text("三")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "甲")
        await send(agent, "/new")
        clock.advance(60)
        await send(agent, "乙")
        await send(agent, "/resume 2")
        await send(agent, "丙")

        #expect(await channel.sentTexts.contains { $0.contains("已切換到：「甲」") })
        #expect(await model.requests[2].messages.untagged == [.user("甲"), .assistant("一"), .user("丙")])
    }

    @Test("/resume 切回舊對話時，服務商換成那段對話最後用的；/new 沿用現在的")
    func resumeFollowsProvider() async throws {
        let clock = StepClock()
        let store = try await SessionStore(path: ":memory:", now: clock.read)
        let mixroute = FakeModel(provider: "mixroute", replies: [.text("一"), .text("三")])
        let linkai = FakeModel(provider: "linkai", replies: [.text("二")])
        let channel = FakeChannel()
        let agent = Agent(
            models: ModelSelection(
                catalog: ModelCatalog(options: [
                    ModelOption(client: mixroute, api: "anthropic"),
                    ModelOption(client: linkai, api: "anthropic"),
                ])),
            channel: channel, store: store, logger: .silent
        ) { "系統提示" }

        await send(agent, "甲")  // 第一次用：第一家 mixroute
        await send(agent, "/providers 2")
        await send(agent, "/new")
        clock.advance(60)
        await send(agent, "乙")  // /new 沿用現在的 linkai
        #expect(await linkai.requests.count == 1)

        await send(agent, "/resume 2")  // 切回「甲」，它最後是 mixroute 回的
        #expect(await channel.sentTexts.contains { $0.contains("服務商：mixroute") })
        await send(agent, "丙")
        #expect(await mixroute.requests.count == 2)
    }

    @Test("/resume 給不存在的編號會講清楚")
    func resumeRejectsBadNumber() async throws {
        let store = try await SessionStore(path: ":memory:")
        let channel = FakeChannel()
        let agent = makeAgent(model: FakeModel(reply: "一"), channel: channel, store: store)
        await send(agent, "甲")
        await send(agent, "/resume 9")
        #expect(await channel.sentTexts.last?.contains("沒有編號 9") == true)
    }

    @Test("還沒有任何對話時 /resume 說沒得恢復")
    func resumeWithoutSessions() async throws {
        let store = try await SessionStore(path: ":memory:")
        let channel = FakeChannel()
        let agent = makeAgent(model: FakeModel(replies: []), channel: channel, store: store)
        await send(agent, "/resume")
        #expect(await channel.sentTexts == ["還沒有可以恢復的對話。"])
    }

    @Test("切到已經在的那段會直接講，不重讀")
    func resumeSameSession() async throws {
        let store = try await SessionStore(path: ":memory:")
        let channel = FakeChannel()
        let agent = makeAgent(model: FakeModel(reply: "一"), channel: channel, store: store)
        await send(agent, "甲")
        await send(agent, "/resume 1")
        #expect(await channel.sentTexts.last?.contains("已經在這段了") == true)
    }

    @Test("別的聊天室的對話不會出現在清單裡")
    func resumeIsScopedToChat() async throws {
        let store = try await SessionStore(path: ":memory:")
        let channel = FakeChannel()
        let agent = makeAgent(
            model: FakeModel(replies: [.text("一"), .text("二")]), channel: channel, store: store)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "甲"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage.typed(chatID: "2", text: "乙"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage.typed(chatID: "2", text: "/resume"))
        await agent.drain()

        let buttons = try #require(await channel.sentButtons.last)
        #expect(buttons.count == 1)
        #expect(buttons[0].label.contains("乙"))
    }
}

/// `/resume` 清單上的時間怎麼顯示。
/// 時區和「現在」都固定住，測試才不會因為跑的時間和機器設定而飄。
@Suite("/resume 清單上的時間")
struct ResumeTimeTextTests {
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
        ResumeCommand.timeText(date, now: now, calendar: calendar)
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
