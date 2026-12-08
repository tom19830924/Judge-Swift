import Foundation
import TestSupport
import Testing

@testable import JudgeKit

@Suite("進行中的對話")
struct ConversationsTests {
    func makeConversations() async throws -> Conversations {
        Conversations(store: try await SessionStore(path: ":memory:"))
    }

    @Test("還沒收到訊息之前沒有進行中的對話")
    func startsEmpty() async throws {
        let conversations = try await makeConversations()
        #expect(await conversations.current(chatID: "1") == nil)
        #expect(await conversations.history(chatID: "1").isEmpty)
        #expect(try await conversations.store.recentSessions(chatID: "1", limit: 10).isEmpty)
    }

    @Test("已經有進行中的對話時不會再開一段")
    func startsOnlyOnce() async throws {
        let conversations = try await makeConversations()
        try await conversations.startIfNeeded(chatID: "1", firstText: "甲")
        try await conversations.startIfNeeded(chatID: "1", firstText: "乙")

        let recent = try await conversations.store.recentSessions(chatID: "1", limit: 10)
        #expect(recent.map(\.title) == ["甲"])
    }

    @Test("連續的用戶訊息在上下文裡併成一則，資料庫照樣分開存")
    func mergesConsecutiveUserMessages() async throws {
        let conversations = try await makeConversations()
        try await conversations.startIfNeeded(chatID: "1", firstText: "甲")
        try await conversations.append(.user("甲"), chatID: "1")
        try await conversations.append(.user("乙"), chatID: "1")

        #expect(await conversations.history(chatID: "1").count == 1)
        let session = try #require(await conversations.current(chatID: "1"))
        let rows = try await conversations.store.messages(of: session.info.id)
        #expect(rows.flatMap(\.content).count == 2)
    }

    @Test("模型的回覆連同原文和來源一起存，讀回來還在")
    func keepsRawAndSource() async throws {
        let conversations = try await makeConversations()
        try await conversations.startIfNeeded(chatID: "1", firstText: "甲")
        try await conversations.append(.user("甲"), chatID: "1")
        let reply = Message(
            role: .assistant, content: [.text("好")], raw: [["type": "text", "text": "好"]],
            provider: "mixroute", model: "claude")
        try await conversations.append(reply, chatID: "1")

        let id = try #require(await conversations.current(chatID: "1")?.info.id)
        #expect(try await conversations.store.messages(of: id).last == reply)
    }

    @Test("沒有進行中的對話時寫入會被略過")
    func ignoresAppendWithoutSession() async throws {
        let conversations = try await makeConversations()
        try await conversations.append(.user("甲"), chatID: "1")
        #expect(await conversations.current(chatID: "1") == nil)
    }

    @Test("半截的工具呼叫會被補成中斷")
    func repairsDanglingToolCall() async throws {
        let conversations = try await makeConversations()
        try await conversations.startIfNeeded(chatID: "1", firstText: "甲")
        try await conversations.append(.user("甲"), chatID: "1")
        let call = ToolCall(id: "call-1", name: "fake_tool", input: [:])
        try await conversations.append(
            Message(role: .assistant, content: [.toolCall(call)]), chatID: "1")

        await conversations.repair(chatID: "1")

        let history = await conversations.history(chatID: "1")
        #expect(history.count == 3)
        #expect(history.last?.role == .user)
    }

    @Test("離開之後下一則訊息開新的一段，舊的還在資料庫")
    func closeStartsOver() async throws {
        let conversations = try await makeConversations()
        try await conversations.startIfNeeded(chatID: "1", firstText: "甲")
        await conversations.close(chatID: "1")
        #expect(await conversations.current(chatID: "1") == nil)

        try await conversations.startIfNeeded(chatID: "1", firstText: "乙")
        let recent = try await conversations.recent(chatID: "1", limit: 10)
        #expect(recent.count == 2)
    }

    @Test("切到舊的一段，上下文從資料庫讀回來")
    func switchesToOlderSession() async throws {
        let conversations = try await makeConversations()
        try await conversations.startIfNeeded(chatID: "1", firstText: "甲")
        try await conversations.append(.user("甲"), chatID: "1")
        try await conversations.append(.assistant("一"), chatID: "1")
        let old = try #require(await conversations.current(chatID: "1")?.info)
        await conversations.close(chatID: "1")
        try await conversations.startIfNeeded(chatID: "1", firstText: "乙")

        let session = try await conversations.switchTo(old, chatID: "1")
        #expect(session.history == [.user("甲"), .assistant("一")])
        #expect(await conversations.current(chatID: "1")?.info.id == old.id)
    }

    @Test("改名同時寫進資料庫和記憶體")
    func renames() async throws {
        let conversations = try await makeConversations()
        try await conversations.startIfNeeded(chatID: "1", firstText: "甲")
        try await conversations.rename(chatID: "1", title: "新名字")

        #expect(await conversations.current(chatID: "1")?.info.title == "新名字")
        let recent = try await conversations.recent(chatID: "1", limit: 1)
        #expect(recent.first?.title == "新名字")
    }

    @Test("接回每個聊天室最近活動的那一段")
    func restoresLatestSessionPerChat() async throws {
        let store = try await SessionStore(path: ":memory:")
        let before = Conversations(store: store)
        try await before.startIfNeeded(chatID: "1", firstText: "甲")
        try await before.append(.user("甲"), chatID: "1")
        try await before.startIfNeeded(chatID: "2", firstText: "乙")
        try await before.append(.user("乙"), chatID: "2")

        let after = Conversations(store: store)
        let restored = try await after.restoreAll()

        #expect(Set(restored.map(\.info.chatID)) == ["1", "2"])
        #expect(await after.history(chatID: "1") == [.user("甲")])
        #expect(await after.history(chatID: "2") == [.user("乙")])
    }

    @Test("標籤寫出標題和訊息數")
    func label() {
        let info = SessionInfo(
            id: "x", chatID: "1", title: "甲", createdAt: Date(), updatedAt: Date())
        #expect(ActiveSession(info: info, history: [.user("一"), .assistant("二")]).label == "「甲」（2 則訊息）")
    }
}
