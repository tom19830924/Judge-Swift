import Foundation

/// 還沒處理的用戶訊息怎麼分批。純邏輯，由 ``Agent`` 在自己的隔離區裡同步操作。
///
/// 連打的訊息併成一批，一起推論、只回一次。每一批的編號就是排進佇列處理它的那件工作的編號。
///
/// 同一批話有兩個人可能來拿：排在佇列裡等著處理它的那件工作（``take(batch:chatID:)``），
/// 或是正在跑的那一輪在下一步開頭接走（``takeOpen(chatID:)``）。誰先拿到就由誰處理；
/// 被拿走之後另一邊看到空的就跳過，所以同一批話不會被講兩次。
struct Inbox {
    /// 每個聊天室「現在還能併進去的那一批」的編號。
    /// 那一批開始處理、被接走、或是收到指令時就關掉，之後的訊息另外開一批。
    private var open: [String: Int] = [:]
    /// 批次編號 → 還沒併進上下文的訊息
    private var pending: [Int: [String]] = [:]
    /// 每個聊天室「這個編號以前的批次都不要做了」
    private var droppedThrough: [String: Int] = [:]

    /// 收一句話。已經有一批開著就併進去；沒有的話以 `id` 開新的一批。
    /// - Returns: 開了新的一批時是 true，呼叫端要排一件工作去處理它
    mutating func add(_ text: String, chatID: String, id: Int) -> Bool {
        if let batch = open[chatID] {
            pending[batch, default: []].append(text)
            return false
        }
        open[chatID] = id
        pending[id] = [text]
        return true
    }

    /// 關掉目前開著的那一批，之後的訊息另開一批
    mutating func close(chatID: String) {
        open[chatID] = nil
    }

    /// 還在等著併進這一輪的插話有幾則
    func waitingCount(chatID: String) -> Int {
        open[chatID].flatMap { pending[$0]?.count } ?? 0
    }

    /// 這一批是不是在用戶喊停之前排進來的
    func isDropped(batch id: Int, chatID: String) -> Bool {
        id <= droppedThrough[chatID] ?? 0
    }

    /// 丟掉這個編號以前（含）排進來的批次。用戶喊停時用：那些是喊停之前講的話。
    ///
    /// 開著的那一批也在其中的話要一起關掉：不關的話，喊停之後打的字會被併進這個
    /// 已經丟掉的批次，永遠不會被處理，聊天室看起來就像卡死了。
    mutating func drop(through id: Int, chatID: String) {
        droppedThrough[chatID] = id
        if let batch = open[chatID], batch <= id { open[chatID] = nil }
    }

    /// 被丟掉的那一批輪到時，清掉它的訊息
    mutating func discard(batch id: Int) {
        pending[id] = nil
    }

    /// 處理這一批的工作輪到了，把整批拿走。之後進來的訊息另外開一批。
    /// - Returns: 空的代表已經被正在跑的那一輪接走了
    mutating func take(batch id: Int, chatID: String) -> [String] {
        if open[chatID] == id { open[chatID] = nil }
        return pending.removeValue(forKey: id) ?? []
    }

    /// 正在跑的那一輪把開著的那一批接走。
    ///
    /// 留下一個空的批次而不是整個刪掉：排在佇列裡的那件工作會看到空的就跳過。
    mutating func takeOpen(chatID: String) -> [String] {
        guard let batch = open[chatID], let texts = pending[batch], !texts.isEmpty else { return [] }
        pending[batch] = []
        open[chatID] = nil
        return texts
    }
}
