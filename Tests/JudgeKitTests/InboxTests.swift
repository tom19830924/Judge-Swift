import Foundation
import Testing

@testable import JudgeKit

/// `#expect` 裡不能呼叫 mutating 方法，所以結果都先取出來再檢查
@Suite("訊息的分批")
struct InboxTests {
    @Test("第一句開新的一批，之後的併進同一批")
    func batchesUntilTaken() {
        var inbox = Inbox()
        let opened = inbox.add("一", chatID: "1", id: 1)
        let openedAgain = inbox.add("二", chatID: "1", id: 2)
        let batch = inbox.take(batch: 1, chatID: "1")

        #expect(opened)
        #expect(openedAgain == false)
        #expect(batch == ["一", "二"])
    }

    @Test("不同聊天室各自分批")
    func separatesChats() {
        var inbox = Inbox()
        let openedFirst = inbox.add("一", chatID: "1", id: 1)
        let openedSecond = inbox.add("二", chatID: "2", id: 2)

        #expect(openedFirst && openedSecond)
        #expect(inbox.waitingCount(chatID: "1") == 1)
        #expect(inbox.waitingCount(chatID: "2") == 1)
    }

    @Test("開始處理之後進來的訊息另開一批")
    func opensNewBatchAfterTake() {
        var inbox = Inbox()
        _ = inbox.add("一", chatID: "1", id: 1)
        _ = inbox.take(batch: 1, chatID: "1")
        let opened = inbox.add("二", chatID: "1", id: 2)
        let batch = inbox.take(batch: 2, chatID: "1")

        #expect(opened)
        #expect(batch == ["二"])
    }

    @Test("關掉之後的訊息另開一批，不併進指令之前的那一批")
    func closeStartsNewBatch() {
        var inbox = Inbox()
        _ = inbox.add("一", chatID: "1", id: 1)
        inbox.close(chatID: "1")
        let opened = inbox.add("二", chatID: "1", id: 3)
        let before = inbox.take(batch: 1, chatID: "1")
        let after = inbox.take(batch: 3, chatID: "1")

        #expect(opened)
        #expect(before == ["一"])
        #expect(after == ["二"])
    }

    @Test("被正在跑的那一輪接走之後，排隊的工作拿到空的，不會講第二次")
    func takeOpenLeavesEmptyBatch() {
        var inbox = Inbox()
        _ = inbox.add("一", chatID: "1", id: 1)
        _ = inbox.add("二", chatID: "1", id: 2)
        let interjected = inbox.takeOpen(chatID: "1")
        let queued = inbox.take(batch: 1, chatID: "1")

        #expect(interjected == ["一", "二"])
        #expect(queued.isEmpty)
    }

    @Test("被接走之後的訊息另開一批")
    func opensNewBatchAfterTakeOpen() {
        var inbox = Inbox()
        _ = inbox.add("一", chatID: "1", id: 1)
        _ = inbox.takeOpen(chatID: "1")
        let opened = inbox.add("二", chatID: "1", id: 2)

        #expect(opened)
    }

    @Test("沒有開著的批次時接不到東西")
    func takeOpenWithoutBatch() {
        var inbox = Inbox()
        let interjected = inbox.takeOpen(chatID: "1")

        #expect(interjected.isEmpty)
    }

    @Test("等著併進去的訊息數")
    func countsWaiting() {
        var inbox = Inbox()
        #expect(inbox.waitingCount(chatID: "1") == 0)
        _ = inbox.add("一", chatID: "1", id: 1)
        _ = inbox.add("二", chatID: "1", id: 2)
        #expect(inbox.waitingCount(chatID: "1") == 2)
        _ = inbox.takeOpen(chatID: "1")
        #expect(inbox.waitingCount(chatID: "1") == 0)
    }

    @Test("喊停時丟掉那個編號以前（含）的批次，之後的不受影響")
    func dropsEarlierBatches() {
        var inbox = Inbox()
        inbox.drop(through: 5, chatID: "1")
        #expect(inbox.isDropped(batch: 5, chatID: "1"))
        #expect(inbox.isDropped(batch: 6, chatID: "1") == false)
        #expect(inbox.isDropped(batch: 5, chatID: "2") == false)
    }

    @Test("喊停時開著的那一批一起關掉，之後的訊息另開一批")
    func dropClosesOpenBatch() {
        var inbox = Inbox()
        _ = inbox.add("一", chatID: "1", id: 1)
        inbox.drop(through: 2, chatID: "1")
        let opened = inbox.add("二", chatID: "1", id: 3)

        #expect(opened)
        #expect(inbox.waitingCount(chatID: "1") == 1)
    }

    @Test("喊停之後才開的那一批不會被關掉")
    func dropKeepsLaterBatch() {
        var inbox = Inbox()
        _ = inbox.add("一", chatID: "1", id: 3)
        inbox.drop(through: 2, chatID: "1")
        let opened = inbox.add("二", chatID: "1", id: 4)

        #expect(opened == false)
        #expect(inbox.waitingCount(chatID: "1") == 2)
    }

    @Test("被丟掉的那一批清掉之後拿不到東西")
    func discardRemovesBatch() {
        var inbox = Inbox()
        _ = inbox.add("一", chatID: "1", id: 1)
        inbox.drop(through: 1, chatID: "1")
        inbox.discard(batch: 1)
        let batch = inbox.take(batch: 1, chatID: "1")

        #expect(batch.isEmpty)
    }
}
