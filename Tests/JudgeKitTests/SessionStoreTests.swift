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
        let info = try await store.createSession(chatID: "100", title: "第一段")

        let found = try await store.session(chatID: "100", id: info.id)
        #expect(found?.title == "第一段")
    }

    @Test("別的聊天室的對話查不到")
    func sessionIsScopedToChat() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲")
        #expect(try await store.session(chatID: "200", id: info.id) == nil)
    }

    @Test("存進去的訊息連內容形狀一起讀得回來")
    func roundTripsMessages() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲")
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

    // MARK: - 原文

    @Test("模型回覆的原文和來源一起存，讀回來位置對得上")
    func roundTripsRawAndSource() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲")
        let call = ToolCall(id: "c1", name: "read_file", input: [:])
        // 中間那塊沒有原文：位置要留著，後面那塊才不會對錯
        let reply = Message(
            role: .assistant,
            content: [.reasoning(Reasoning(id: "rsn_a", text: "先想")), .toolCall(call), .text("好")],
            raw: [["type": "thinking", "signature": "S1"], nil, ["type": "text", "text": "好"]],
            provider: "mixroute", model: "claude-opus-5")
        try await store.append(.user("嗨"), to: info.id)
        try await store.append(reply, to: info.id)
        try await store.append(.toolResults([ToolResult(callID: "c1", content: "內容")]), to: info.id)

        let messages = try await store.messages(of: info.id)
        #expect(messages[1] == reply)
        #expect(messages[0].raw == nil)
        #expect(messages[0].provider == nil)
    }

    @Test("通用的 content 裡看不到原文")
    func keepsRawOutOfContent() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲")
        try await store.append(
            Message(
                role: .assistant, content: [.reasoning(Reasoning(id: "rsn_a", text: "先想"))],
                raw: [["type": "thinking", "signature": "SECRET-SIG"]], provider: "mixroute", model: "m"),
            to: info.id)

        let rows = try await store.database.query("SELECT content, raw FROM messages")
        let content = try #require(rows.first?.string("content"))
        #expect(content.contains("rsn_a"))
        #expect(!content.contains("SECRET-SIG"))
        #expect(rows.first?.string("raw")?.contains("SECRET-SIG") == true)
    }

    @Test("原文解不開時退回通用格式，訊息照樣讀得回來")
    func fallsBackWhenRawIsBroken() async throws {
        let collector = LogCollector()
        let store = try await SessionStore(path: ":memory:", logger: collector.logger())
        let info = try await store.createSession(chatID: "100", title: "甲")
        try await store.database.run(
            """
            INSERT INTO messages (session_id, role, content, raw, provider, model, created_at)
            VALUES (?, 'assistant', ?, 'not json', 'mixroute', 'm', 0)
            """,
            [.text(info.id), .text(#"[{"type":"text","text":"好"}]"#)])

        let messages = try await store.messages(of: info.id)
        #expect(messages.map(\.text) == ["好"])
        #expect(messages[0].raw == nil)
        #expect(collector.lines.contains { $0.contains("原文解不開") })
    }

    @Test("時間存成 Unix time 毫秒，讀回來是同一個時間")
    func storesMilliseconds() async throws {
        let moment = Date(timeIntervalSince1970: 1_700_000_000.123)
        let store = try await SessionStore(path: ":memory:", now: { moment })
        let info = try await store.createSession(chatID: "100", title: "甲")
        try await store.append(.user("嗨"), to: info.id)

        let rows = try await store.database.query("SELECT created_at FROM sessions")
        #expect(rows.first?.int("created_at") == 1_700_000_000_123)
        let messageRows = try await store.database.query("SELECT created_at FROM messages")
        #expect(messageRows.first?.int("created_at") == 1_700_000_000_123)
        let found = try #require(try await store.session(chatID: "100", id: info.id))
        #expect(abs(found.createdAt.timeIntervalSince(moment)) < 0.001)
    }

    @Test("存訊息會更新最後活動時間")
    func appendTouchesSession() async throws {
        let clock = StepClock()
        let store = try await SessionStore(path: ":memory:", now: clock.read)
        let info = try await store.createSession(chatID: "100", title: "甲")
        clock.advance(60)
        try await store.append(.user("嗨"), to: info.id)

        let found = try await store.session(chatID: "100", id: info.id)
        #expect(found?.updatedAt == info.createdAt.addingTimeInterval(60))
    }

    @Test("最近的對話照最後活動時間排，新的在前")
    func listsRecentSessionsNewestFirst() async throws {
        let clock = StepClock()
        let store = try await SessionStore(path: ":memory:", now: clock.read)
        let first = try await store.createSession(chatID: "100", title: "舊")
        clock.advance(60)
        let second = try await store.createSession(chatID: "100", title: "新")

        let recent = try await store.recentSessions(chatID: "100", limit: 10)
        #expect(recent.map(\.id) == [second.id, first.id])
    }

    @Test("清單只含這個聊天室的對話，而且不超過上限")
    func listRespectsChatAndLimit() async throws {
        let clock = StepClock()
        let store = try await SessionStore(path: ":memory:", now: clock.read)
        for index in 1...3 {
            clock.advance(60)
            _ = try await store.createSession(chatID: "100", title: "甲\(index)")
        }
        _ = try await store.createSession(chatID: "200", title: "乙")

        #expect(try await store.recentSessions(chatID: "100", limit: 2).count == 2)
        #expect(try await store.recentSessions(chatID: "200", limit: 10).map(\.title) == ["乙"])
    }

    @Test("列得出有過對話的聊天室")
    func listsChatIDs() async throws {
        let store = try await makeStore()
        _ = try await store.createSession(chatID: "100", title: "甲")
        _ = try await store.createSession(chatID: "100", title: "乙")
        _ = try await store.createSession(chatID: "200", title: "丙")
        #expect(try await store.chatIDs().sorted() == ["100", "200"])
    }

    @Test("改標題改得掉")
    func renamesSession() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "舊名")
        try await store.rename(sessionID: info.id, title: "新名")
        #expect(try await store.session(chatID: "100", id: info.id)?.title == "新名")
    }

    @Test("連續的用戶訊息讀回來時合併成一則")
    func mergesConsecutiveUserMessages() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲")
        try await store.append(.user("一"), to: info.id)
        try await store.append(.user("二"), to: info.id)

        let messages = try await store.messages(of: info.id)
        #expect(messages.count == 1)
        #expect(messages[0].text == "一二")
    }

    @Test("同一個來源連續兩則回覆合併時，原文跟著接起來")
    func mergesRawFromSameSource() {
        let one = Message(role: .assistant, content: [.text("一")], raw: [["n": 1]], provider: "p", model: "m")
        let two = Message(role: .assistant, content: [.text("二")], raw: [["n": 2]], provider: "p", model: "m")
        let merged = SessionStore.merged([one, two])
        #expect(merged.count == 1)
        #expect(merged[0].raw == [["n": 1], ["n": 2]])
        #expect(merged[0].provider == "p")
    }

    @Test("不同來源的回覆合併時，原文和來源都清掉，只剩通用格式")
    func mergeDropsRawAcrossSources() {
        let one = Message(role: .assistant, content: [.text("一")], raw: [["n": 1]], provider: "p", model: "a")
        let two = Message(role: .assistant, content: [.text("二")], raw: [["n": 2]], provider: "p", model: "b")
        let merged = SessionStore.merged([one, two])
        #expect(merged[0].content == [.text("一"), .text("二")])
        #expect(merged[0].raw == nil)
        #expect(merged[0].model == nil)
    }

    @Test("缺少結果的工具呼叫會補上中斷的結果")
    func repairsMissingToolResults() async throws {
        let store = try await makeStore()
        let info = try await store.createSession(chatID: "100", title: "甲")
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
        let info = try await store.createSession(chatID: "100", title: "甲")
        try await store.append(.user("嗨"), to: info.id)
        // 直接塞一筆舊格式（編譯器合成的 `_0`）進去，模擬格式換過之後讀到的舊紀錄
        try await store.database.run(
            "INSERT INTO messages (session_id, role, content, created_at) VALUES (?, ?, ?, ?)",
            [.text(info.id), .text("user"), .text(#"[{"text":{"_0":"舊格式"}}]"#), .int(0)])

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
            ids.insert(try await store.createSession(chatID: "100", title: "甲\(index)").id)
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
