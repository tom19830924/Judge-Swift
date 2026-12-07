import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("SessionStore")
struct SessionStoreTests {
    /// 每個測試各開一個記憶體資料庫，彼此不影響
    func makeStore() async throws -> SessionStore {
        try await SessionStore(path: ":memory:")
    }

    @Test("開一段對話並讀得回來")
    func createsAndReadsSession() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "第一段", model: "m")

        let found = try await store.session(chatID: "100", id: info.id)
        #expect(found?.title == "第一段")
        #expect(found?.model == "m")
        #expect(found?.messageCount == 0)
        #expect(found?.lastInputTokens == nil)
    }

    @Test("別的聊天室的對話查不到")
    func sessionIsScopedToChat() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲", model: "m")
        #expect(try await store.session(chatID: "200", id: info.id) == nil)
    }

    @Test("存進去的訊息連內容形狀一起讀得回來")
    func roundTripsMessages() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲", model: "m")
        let call = ToolCall(id: "c1", name: "read_file", input: ["path": "a.txt"])
        try await store.append(.user("嗨"), to: info.id)
        try await store.append(Message(role: .assistant, content: [.toolCall(call)]), to: info.id)
        try await store.append(.toolResults([ToolResult(callID: "c1", content: "內容")]), to: info.id)
        try await store.append(.assistant("好了"), to: info.id)

        let messages = try await store.messages(of: info.id)
        #expect(messages.count == 4)
        #expect(messages[0].text == "嗨")
        #expect(messages[1].toolCalls == [call])
        #expect(messages[3].text == "好了")
    }

    // MARK: - 專屬資料

    @Test("推理的專屬資料分開存，讀回來掛回同一塊")
    func roundTripsBlockExtras() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲", model: "m")
        let first = Reasoning(
            id: "rsn_a", text: "先想",
            extra: BlockExtra(provider: "mixroute", model: "claude-opus-5", data: ["signature": "S1"]))
        // 同一則裡兩塊推理：確認兩筆專屬資料都對到剛寫入的那則訊息
        let second = Reasoning(
            id: "rsn_b", text: "",
            extra: BlockExtra(provider: "mixroute", model: "claude-opus-5", data: ["signature": "S2"]))
        let call = ToolCall(id: "c1", name: "read_file", input: [:])
        try await store.append(.user("嗨"), to: info.id)
        try await store.append(
            Message(role: .assistant, content: [.reasoning(first), .toolCall(call), .reasoning(second)]),
            to: info.id)
        try await store.append(.toolResults([ToolResult(callID: "c1", content: "內容")]), to: info.id)

        let messages = try await store.messages(of: info.id)
        #expect(messages[1].content == [.reasoning(first), .toolCall(call), .reasoning(second)])
    }

    @Test("通用的 content 裡看不到專屬資料")
    func keepsExtrasOutOfContent() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲", model: "m")
        let reasoning = Reasoning(
            id: "rsn_a", text: "先想",
            extra: BlockExtra(provider: "mixroute", model: "m", data: ["signature": "SECRET-SIG"]))
        try await store.append(Message(role: .assistant, content: [.reasoning(reasoning)]), to: info.id)

        let rows = try await store.database.query("SELECT content FROM messages")
        let content = try #require(rows.first?.string("content"))
        #expect(content.contains("rsn_a"))
        #expect(!content.contains("SECRET-SIG"))
        #expect(!content.contains("mixroute"))
    }

    @Test("沒有專屬資料的推理讀回來就只有通用部分")
    func readsReasoningWithoutExtras() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲", model: "m")
        try await store.append(
            Message(role: .assistant, content: [.reasoning(Reasoning(id: "rsn_a", text: "想")), .text("好")]),
            to: info.id)
        let messages = try await store.messages(of: info.id)
        #expect(messages[0].content == [.reasoning(Reasoning(id: "rsn_a", text: "想")), .text("好")])
    }

    @Test("專屬資料只屬於自己的對話，不會被別段的同名 id 蓋掉")
    func extrasAreScopedToSession() async throws {
        let store = try await makeStore()
        let one = try await store.createSession(chatID: "100", title: "甲", model: "m")
        let two = try await store.createSession(chatID: "100", title: "乙", model: "m")
        let extra = BlockExtra(provider: "mixroute", model: "m", data: ["signature": "S1"])
        try await store.append(
            Message(role: .assistant, content: [.reasoning(Reasoning(id: "rsn_a", text: "", extra: extra))]),
            to: one.id)
        try await store.append(
            Message(role: .assistant, content: [.reasoning(Reasoning(id: "rsn_x", text: ""))]), to: two.id)

        let messages = try await store.messages(of: two.id)
        guard case .reasoning(let reasoning) = messages.first?.content.first else {
            Issue.record("應該是推理")
            return
        }
        #expect(reasoning.extra == nil)
    }

    @Test("存訊息會累加則數並記下 token 數")
    func appendUpdatesStats() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲", model: "m")
        try await store.append(.user("嗨"), to: info.id)
        try await store.append(.assistant("你好"), to: info.id, model: "m2", inputTokens: 1234)

        let found = try await store.session(chatID: "100", id: info.id)
        #expect(found?.messageCount == 2)
        #expect(found?.model == "m2")
        #expect(found?.lastInputTokens == 1234)
    }

    @Test("沒給 token 數時沿用上次記下的值")
    func keepsPreviousTokens() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲", model: "m")
        try await store.append(.assistant("一"), to: info.id, inputTokens: 500)
        try await store.append(.user("二"), to: info.id)
        #expect(try await store.session(chatID: "100", id: info.id)?.lastInputTokens == 500)
    }

    @Test("最近的對話照最後活動時間排，新的在前")
    func listsRecentSessionsNewestFirst() async throws {
        let clock = StepClock()
        let store = try await SessionStore(path: ":memory:", now: clock.read)
        let first = try await store.createSession(chatID: "100", title: "舊", model: "m")
        clock.advance(60)
        let second = try await store.createSession(chatID: "100", title: "新", model: "m")

        let recent = try await store.recentSessions(chatID: "100", limit: 10)
        #expect(recent.map(\.id) == [second.id, first.id])
    }

    @Test("清單只含這個聊天室的對話，而且不超過上限")
    func listRespectsChatAndLimit() async throws {
        let clock = StepClock()
        let store = try await SessionStore(path: ":memory:", now: clock.read)
        for index in 1...3 {
            clock.advance(60)
            _ = try await store.createSession(chatID: "100", title: "甲\(index)", model: "m")
        }
        _ = try await store.createSession(chatID: "200", title: "乙", model: "m")

        #expect(try await store.recentSessions(chatID: "100", limit: 2).count == 2)
        #expect(try await store.recentSessions(chatID: "200", limit: 10).map(\.title) == ["乙"])
    }

    @Test("列得出有過對話的聊天室")
    func listsChatIDs() async throws {
        let store = try await makeStore()
        _ = try await store.createSession(chatID: "100", title: "甲", model: "m")
        _ = try await store.createSession(chatID: "100", title: "乙", model: "m")
        _ = try await store.createSession(chatID: "200", title: "丙", model: "m")
        #expect(try await store.chatIDs().sorted() == ["100", "200"])
    }

    @Test("改標題改得掉")
    func renamesSession() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "舊名", model: "m")
        try await store.rename(sessionID: info.id, title: "新名")
        #expect(try await store.session(chatID: "100", id: info.id)?.title == "新名")
    }

    @Test("連續的用戶訊息讀回來時合併成一則")
    func mergesConsecutiveUserMessages() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲", model: "m")
        try await store.append(.user("一"), to: info.id)
        try await store.append(.user("二"), to: info.id)

        let messages = try await store.messages(of: info.id)
        #expect(messages.count == 1)
        #expect(messages[0].text == "一二")
    }

    @Test("缺少結果的工具呼叫會補上中斷的結果")
    func repairsMissingToolResults() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲", model: "m")
        try await store.append(.user("做事"), to: info.id)
        try await store.append(
            Message(role: .assistant, content: [.toolCall(ToolCall(id: "c1", name: "t"))]),
            to: info.id)

        let messages = try await store.messages(of: info.id)
        #expect(messages.count == 3)
        guard case .toolResult(let result) = messages[2].content.first else {
            Issue.record("最後一則應該是工具結果")
            return
        }
        #expect(result.callID == "c1")
        #expect(result.isError)
    }

    @Test("只缺一部分結果時，只補缺的那些")
    func repairsOnlyMissingResults() throws {
        let messages: [Message] = [
            .user("做事"),
            Message(
                role: .assistant,
                content: [
                    .toolCall(ToolCall(id: "c1", name: "t")), .toolCall(ToolCall(id: "c2", name: "t")),
                ]),
            .toolResults([ToolResult(callID: "c2", content: "好")]),
        ]
        let repaired = SessionStore.repaired(messages)
        let ids = repaired[2].content.compactMap { block -> String? in
            if case .toolResult(let result) = block { return result.callID }
            return nil
        }
        #expect(ids == ["c1", "c2"])
    }

    @Test("沒有對應呼叫的工具結果會被丟掉")
    func dropsOrphanToolResults() throws {
        let messages: [Message] = [
            .user("做事"),
            // 前一則 assistant 解不開被略過時，剩下的結果就成了孤兒
            .toolResults([ToolResult(callID: "c1", content: "內容")]),
            .assistant("好了"),
        ]
        let repaired = SessionStore.repaired(messages)
        #expect(repaired.count == 2)
        #expect(repaired[0].text == "做事")
        #expect(repaired[1].text == "好了")
    }

    @Test("同一則裡孤兒的丟掉，對得上的留著")
    func keepsMatchedResultsAmongOrphans() throws {
        let messages: [Message] = [
            .user("做事"),
            Message(role: .assistant, content: [.toolCall(ToolCall(id: "c1", name: "t"))]),
            .toolResults([
                ToolResult(callID: "c1", content: "對得上"), ToolResult(callID: "x9", content: "孤兒"),
            ]),
        ]
        let repaired = SessionStore.repaired(messages)
        let ids = repaired[2].content.compactMap { block -> String? in
            if case .toolResult(let result) = block { return result.callID }
            return nil
        }
        #expect(ids == ["c1"])
    }

    @Test("孤兒清光後剩下空訊息，不會留下空的一則")
    func dropsEmptiedMessages() throws {
        let messages: [Message] = [.user("做事"), .toolResults([ToolResult(callID: "c1", content: "孤兒")])]
        #expect(SessionStore.repaired(messages).count == 1)
    }

    @Test("解不開的訊息會記 log，不會默默消失")
    func logsUndecodableMessages() async throws {
        let collector = LogCollector()
        let store = try await SessionStore(path: ":memory:", logger: collector.logger())
        let info = try await store.createSession(chatID: "100", title: "甲", model: "m")
        try await store.append(.user("嗨"), to: info.id)
        // 直接塞一筆舊格式（編譯器合成的 `_0`）進去，模擬格式換過之後讀到的舊紀錄
        try await store.database.run(
            "INSERT INTO messages (session_id, role, content, created_at) VALUES (?, ?, ?, ?)",
            [.text(info.id), .text("user"), .text(#"[{"text":{"_0":"舊格式"}}]"#), .text("2026-01-01")])

        let messages = try await store.messages(of: info.id)
        #expect(messages.map(\.text) == ["嗨"])
        #expect(collector.lines.contains { $0.contains("解不開") })
    }

    @Test("ID 看得出開始的時間")
    func idEncodesTime() throws {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day) = (2026, 12, 1)
        (parts.hour, parts.minute, parts.second) = (16, 3, 9)
        let date = try #require(Calendar.current.date(from: parts))
        #expect(SessionStore.makeID(at: date).hasPrefix("20261201-160309-"))
    }

    @Test("同一秒開很多段對話也不會撞 ID")
    func idsStayUniqueWithinOneSecond() async throws {
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        let store = try await SessionStore(path: ":memory:", now: { fixed })
        var ids: Set<String> = []
        for index in 1...20 {
            ids.insert(try await store.createSession(chatID: "100", title: "甲\(index)", model: "m").id)
        }
        #expect(ids.count == 20)
    }
}

/// 測試用的時鐘：時間只有在明確推進時才會變，排序才可預期
final class StepClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_700_000_000)

    var read: @Sendable () -> Date {
        { [self] in lock.withLock { date } }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { date += seconds }
    }
}
