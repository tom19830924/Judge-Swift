import Foundation
import Testing

@testable import JudgeKit

@Suite("每個聊天室的佇列")
struct ChatQueueTests {
    @Test("新的工作接在同一個聊天室最後一件的後面")
    func lastIsTheNewestTask() {
        var queue = ChatQueue()
        let first = Task {}
        let second = Task {}
        queue.append(first, chatID: "1", id: 1)
        #expect(queue.last(chatID: "1") == first)
        queue.append(second, chatID: "1", id: 2)
        #expect(queue.last(chatID: "1") == second)
    }

    @Test("不同聊天室互不等待")
    func chatsAreIndependent() {
        var queue = ChatQueue()
        queue.append(Task {}, chatID: "1", id: 1)
        #expect(queue.last(chatID: "2") == nil)
    }

    @Test("前一件做完時，後面已經排進來的工作不會被清掉")
    func finishKeepsNewerTail() {
        var queue = ChatQueue()
        let second = Task {}
        queue.append(Task {}, chatID: "1", id: 1)
        queue.append(second, chatID: "1", id: 2)
        queue.finish(chatID: "1", id: 1)
        #expect(queue.last(chatID: "1") == second)
        queue.finish(chatID: "1", id: 2)
        #expect(queue.last(chatID: "1") == nil)
    }

    @Test("等全部做完時，收到就處理的工作也算在內")
    func nextIncludesUrgent() {
        var queue = ChatQueue()
        #expect(queue.next == nil)
        let urgent = Task {}
        queue.addUrgent(urgent, id: 1)
        #expect(queue.next == urgent)
        queue.finishUrgent(id: 1)
        #expect(queue.next == nil)
    }

    @Test("排隊的工作比收到就處理的先等")
    func nextPrefersQueued() {
        var queue = ChatQueue()
        let queued = Task {}
        queue.addUrgent(Task {}, id: 1)
        queue.append(queued, chatID: "1", id: 2)
        #expect(queue.next == queued)
    }
}
