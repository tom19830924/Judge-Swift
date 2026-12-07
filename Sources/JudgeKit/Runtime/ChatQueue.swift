import Foundation

/// 每個聊天室一次只處理一件工作：新的工作接在同一個聊天室前一件的後面，不同聊天室互不等待。
///
/// 只記帳，不建立 Task：工作做完要回頭通知 ``Agent``（``finish(chatID:id:)``），
/// 所以 Task 由 Agent 建，這裡記下每個聊天室排在最後的是哪一件。
/// 由 Agent 在自己的隔離區裡同步操作，排隊的順序才跟收到訊息的順序一致。
struct ChatQueue {
    /// 排在佇列最後的工作。id 用來判斷尾端是不是還是自己（Task 不能比對是不是同一件）
    private struct Tail {
        var id: Int
        var task: Task<Void, Never>
    }

    private var tails: [String: Tail] = [:]
    /// 不排隊、收到就處理的工作（目前只有停止按鈕）。``next`` 也要算進去，
    /// 否則等待全部做完的人會在回應送出之前就結束。
    private var urgent: [Int: Task<Void, Never>] = [:]

    /// 這個聊天室目前排在最後的工作，新的工作要先等它做完
    func last(chatID: String) -> Task<Void, Never>? {
        tails[chatID]?.task
    }

    /// 記下新排進來的工作，它成為這個聊天室的最後一件
    mutating func append(_ task: Task<Void, Never>, chatID: String, id: Int) {
        tails[chatID] = Tail(id: id, task: task)
    }

    /// 工作做完了。尾端還是自己時才清掉，不然會把後面排進來的工作弄丟。
    mutating func finish(chatID: String, id: Int) {
        if tails[chatID]?.id == id { tails[chatID] = nil }
    }

    mutating func addUrgent(_ task: Task<Void, Never>, id: Int) {
        urgent[id] = task
    }

    mutating func finishUrgent(id: Int) {
        urgent[id] = nil
    }

    /// 還沒做完的任何一件工作，沒有就是 nil。排隊的先，收到就處理的後。
    var next: Task<Void, Never>? {
        tails.values.first?.task ?? urgent.values.first
    }
}
