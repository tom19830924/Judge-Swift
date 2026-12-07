import Foundation
import Foundry

/// 進行中的一段對話：基本資料加上送給模型的完整上下文
struct ActiveSession: Sendable {
    var info: SessionInfo
    var history: [Message]

    /// 回報目前在哪一段、有多少內容
    var label: String {
        "「\(info.title)」（\(history.count) 則訊息）"
    }
}

/// 每個聊天室目前在哪一段對話，以及它的上下文。
///
/// 記憶體裡的上下文和資料庫要一起改，所以寫入都走這裡：
/// 記憶體裡的是下一次送給模型的樣子（連續的用戶訊息會合併），資料庫照原樣分開存。
/// 沒有進行中的對話，代表下一則訊息要開新的一段。
actor Conversations {
    let store: SessionStore
    /// 寫進資料庫的模型名稱
    let model: String
    private var active: [String: ActiveSession] = [:]

    init(store: SessionStore, model: String) {
        self.store = store
        self.model = model
    }

    func current(chatID: String) -> ActiveSession? {
        active[chatID]
    }

    /// 下一次要送給模型的上下文。還沒開始的話是空的。
    func history(chatID: String) -> [Message] {
        active[chatID]?.history ?? []
    }

    /// 收到第一則訊息才開新的一段，空的對話不會留在清單裡
    func startIfNeeded(chatID: String, firstText: String) async throws {
        guard active[chatID] == nil else { return }
        let info = try await store.createSession(
            chatID: chatID, title: SessionTitle.from(firstText), model: model)
        active[chatID] = ActiveSession(info: info, history: [])
    }

    /// 寫進資料庫，同時加進記憶體裡的上下文。
    ///
    /// 上一則已經是用戶訊息時（例如上一輪出錯停住），上下文裡要合併成一則，
    /// 維持用戶與模型交替，否則 API 會拒絕。資料庫照樣分開存，讀回來時再合併。
    func append(_ message: Message, chatID: String, usage: Usage? = nil) async throws {
        guard var session = active[chatID] else { return }
        if message.role == .user, session.history.last?.role == .user {
            session.history[session.history.count - 1].content += message.content
        } else {
            session.history.append(message)
        }
        session.info.messageCount += 1
        if let usage { session.info.lastInputTokens = usage.inputTokens }
        active[chatID] = session
        try await store.append(
            message, to: session.info.id, model: model, inputTokens: usage?.inputTokens)
    }

    /// 把目前的上下文修成 API 接受的形狀。跟重啟後讀回來時做的是同一件事。
    func repair(chatID: String) {
        guard var session = active[chatID] else { return }
        session.history = SessionStore.repaired(session.history)
        active[chatID] = session
    }

    /// 離開目前這段，下一則訊息會開新的一段。舊的內容留在資料庫裡。
    func close(chatID: String) {
        active[chatID] = nil
    }

    /// 這個聊天室最近的幾段對話，最後活動時間新的在前
    func recent(chatID: String, limit: Int) async throws -> [SessionInfo] {
        try await store.recentSessions(chatID: chatID, limit: limit)
    }

    /// 切到另一段對話，上下文從資料庫讀回來
    func switchTo(_ info: SessionInfo, chatID: String) async throws -> ActiveSession {
        let session = try await load(info)
        active[chatID] = session
        return session
    }

    /// 幫目前這段改名。沒有進行中的對話就什麼都不做。
    func rename(chatID: String, title: String) async throws {
        guard let id = active[chatID]?.info.id else { return }
        try await store.rename(sessionID: id, title: title)
        active[chatID]?.info.title = title
    }

    /// 接回每個聊天室最近活動的那段對話，回傳接回了哪些。
    ///
    /// 不另外記「剛剛在哪一段」：剛打完 /new 還沒傳訊息就重啟的話，會接回 /new 之前那段。
    /// 個別聊天室讀不回來就跳過，不影響其他聊天室。
    /// - Throws: 連有哪些聊天室都讀不到時
    func restoreAll() async throws -> [ActiveSession] {
        var restored: [ActiveSession] = []
        for chatID in try await store.chatIDs() {
            guard let latest = try? await store.recentSessions(chatID: chatID, limit: 1).first,
                let session = try? await load(latest)
            else { continue }
            active[chatID] = session
            restored.append(session)
        }
        return restored
    }

    private func load(_ info: SessionInfo) async throws -> ActiveSession {
        ActiveSession(info: info, history: try await store.messages(of: info.id))
    }
}
