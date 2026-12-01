import Foundation
import Foundry
import SQLiteKit

/// 一段對話的基本資料。訊息內容不在這裡，要另外用 ``SessionStore/messages(of:)`` 讀。
public struct SessionInfo: Sendable, Hashable {
    /// 格式是 `20261201-160312-ab`，看 ID 就知道什麼時候開的
    public var id: String
    public var chatID: String
    /// 用第一句話當標題，可以之後改
    public var title: String
    public var model: String
    public var createdAt: Date
    public var updatedAt: Date
    public var messageCount: Int
    /// 最後一次呼叫模型送進去的 token 數；nil 表示還不知道（還沒呼叫過，或服務商沒回報）
    public var lastInputTokens: Int?

    public init(
        id: String, chatID: String, title: String, model: String, createdAt: Date, updatedAt: Date,
        messageCount: Int = 0, lastInputTokens: Int? = nil,
    ) {
        self.id = id
        self.chatID = chatID
        self.title = title
        self.model = model
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messageCount = messageCount
        self.lastInputTokens = lastInputTokens
    }
}

/// 對話紀錄的儲存：一個聊天室可以有很多段對話（session），每段各自存自己的訊息。
///
/// 每則訊息一進來就寫進資料庫，所以程式當掉也只會掉最後沒跑完的那一步。
/// 讀回來時會修復成 API 接受的形狀（見 ``repaired(_:)``）。
public actor SessionStore {
    let database: Database
    /// 產生 ID 時用的時間來源，測試可以固定住
    let now: @Sendable () -> Date

    static let schema = """
        CREATE TABLE IF NOT EXISTS sessions (
          id TEXT PRIMARY KEY,
          chat_id TEXT NOT NULL,
          title TEXT NOT NULL,
          model TEXT NOT NULL,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          message_count INTEGER NOT NULL DEFAULT 0,
          last_input_tokens INTEGER
        );
        CREATE INDEX IF NOT EXISTS sessions_by_chat ON sessions (chat_id, updated_at);

        CREATE TABLE IF NOT EXISTS messages (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          session_id TEXT NOT NULL REFERENCES sessions (id),
          role TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
          content TEXT NOT NULL,
          created_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS messages_by_session ON messages (session_id, id);
        """

    public init(path: String, now: @escaping @Sendable () -> Date = Date.init) async throws {
        self.database = try Database(path: path)
        self.now = now
        // WAL 讓讀寫不互相擋；foreign_keys 預設是關的，要自己開
        try await database.execute("PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;")
        try await database.execute(Self.schema)
    }

    /// 開一段新對話。同一秒開兩段才可能撞 ID，撞了就換一組亂碼重試。
    public func createSession(
        chatID: String, title: String, model: String
    ) async throws
        -> SessionInfo
    {
        for attempt in 1...5 {
            let timestamp = now()
            let info = SessionInfo(
                id: Self.makeID(at: timestamp), chatID: chatID, title: title, model: model,
                createdAt: timestamp, updatedAt: timestamp)
            do {
                try await database.run(
                    """
                    INSERT INTO sessions (id, chat_id, title, model, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    [
                        .text(info.id), .text(chatID), .text(title), .text(model),
                        .text(Self.text(timestamp)), .text(Self.text(timestamp)),
                    ])
                return info
            } catch {
                guard attempt < 5, await database.lastErrorWasConstraint else { throw error }
            }
        }
        throw RuntimeError.message("開新對話失敗：產生不出沒被用過的 ID")
    }

    /// 存一則訊息並更新這段對話的統計，兩件事在同一筆交易裡完成。
    /// - Parameters:
    ///   - message: 要存的訊息
    ///   - sessionID: 存到哪一段對話
    ///   - model: 這次用的模型，nil 表示維持原值
    ///   - inputTokens: 這次呼叫模型送進去的 token 數，nil 表示維持原值
    /// - Throws: ``SQLiteError`` 如果寫入失敗
    public func append(
        _ message: Message, to sessionID: String, model: String? = nil, inputTokens: Int? = nil,
    ) async throws {
        let timestamp = Self.text(now())
        let content = try Self.encode(message.content)
        try await database.transaction([
            (
                "INSERT INTO messages (session_id, role, content, created_at) VALUES (?, ?, ?, ?)",
                [.text(sessionID), .text(message.role.rawValue), .text(content), .text(timestamp)]
            ),
            (
                """
                UPDATE sessions SET message_count = message_count + 1, updated_at = ?,
                  model = COALESCE(?, model), last_input_tokens = COALESCE(?, last_input_tokens)
                WHERE id = ?
                """,
                [.text(timestamp), .text(model), .int(inputTokens), .text(sessionID)]
            ),
        ])
    }

    /// 找一段對話。只找得到這個聊天室自己的，別的聊天室的 ID 查不到。
    public func session(chatID: String, id: String) async throws -> SessionInfo? {
        let rows = try await database.query(
            "SELECT * FROM sessions WHERE id = ? AND chat_id = ?", [.text(id), .text(chatID)])
        return rows.first.flatMap(Self.info)
    }

    /// 這個聊天室最近的幾段對話，最後活動時間新的在前
    public func recentSessions(chatID: String, limit: Int) async throws -> [SessionInfo] {
        let rows = try await database.query(
            "SELECT * FROM sessions WHERE chat_id = ? ORDER BY updated_at DESC, id DESC LIMIT ?",
            [.text(chatID), .int(limit)])
        return rows.compactMap(Self.info)
    }

    /// 有過對話的聊天室。啟動時用來決定要接回哪些對話。
    public func chatIDs() async throws -> [String] {
        try await database.query("SELECT DISTINCT chat_id FROM sessions")
            .compactMap { $0.string("chat_id") }
    }

    public func rename(sessionID: String, title: String) async throws {
        try await database.run(
            "UPDATE sessions SET title = ? WHERE id = ?", [.text(title), .text(sessionID)])
    }

    /// 讀回一段對話的所有訊息，並修復成 API 接受的形狀
    public func messages(of sessionID: String) async throws -> [Message] {
        let rows = try await database.query(
            "SELECT role, content FROM messages WHERE session_id = ? ORDER BY id", [.text(sessionID)])
        let messages = rows.compactMap(Self.message)
        return Self.repaired(messages)
    }

    // MARK: - 轉換

    /// ID 用本機時間加兩個位元的亂碼，排序起來就是時間順序
    static func makeID(at date: Date) -> String {
        let parts = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)
        let pad = { (value: Int?) in String(format: "%02d", value ?? 0) }
        let random = String(format: "%04x", Int.random(in: 0..<0x1_0000))
        return "\(parts.year ?? 0)\(pad(parts.month))\(pad(parts.day))"
            + "-\(pad(parts.hour))\(pad(parts.minute))\(pad(parts.second))-\(random)"
    }

    /// 時間一律存 ISO 8601，字串排序就等於時間排序
    static func text(_ date: Date) -> String {
        date.formatted(.iso8601)
    }

    static func date(_ text: String?) -> Date? {
        text.flatMap { try? Date($0, strategy: .iso8601) }
    }

    static func encode(_ content: [ContentBlock]) throws -> String {
        let data = try JSONEncoder().encode(content)
        return String(decoding: data, as: UTF8.self)
    }

    static func info(_ row: Row) -> SessionInfo? {
        guard
            let id = row.string("id"), let chatID = row.string("chat_id"),
            let title = row.string("title"), let model = row.string("model"),
            let createdAt = date(row.string("created_at")),
            let updatedAt = date(row.string("updated_at"))
        else { return nil }
        return SessionInfo(
            id: id, chatID: chatID, title: title, model: model, createdAt: createdAt,
            updatedAt: updatedAt, messageCount: row.int("message_count") ?? 0,
            lastInputTokens: row.int("last_input_tokens"))
    }

    /// 解不開的訊息直接略過：少一則總比整段對話讀不出來好
    static func message(_ row: Row) -> Message? {
        guard
            let role = row.string("role").flatMap(Message.Role.init),
            let content = row.string("content").flatMap({ try? decode($0) })
        else { return nil }
        return Message(role: role, content: content)
    }

    static func decode(_ json: String) throws -> [ContentBlock] {
        try JSONDecoder().decode([ContentBlock].self, from: Data(json.utf8))
    }

    /// 讓讀回來的對話符合 Messages API 的規則：
    /// - 連續的用戶訊息合併成一則（記憶體裡本來就是合併的，資料庫是分開存的）
    /// - 工具呼叫一定要有對應的結果（跑到一半當機就會缺），缺的補上「中斷」
    static func repaired(_ messages: [Message]) -> [Message] {
        var result: [Message] = []
        for message in messages {
            if message.role == .user, result.last?.role == .user {
                result[result.count - 1].content += message.content
            } else {
                result.append(message)
            }
        }

        var index = 0
        while index < result.count {
            defer { index += 1 }
            let callIDs = result[index].toolCalls.map(\.id)
            guard result[index].role == .assistant, !callIDs.isEmpty else { continue }

            if index + 1 >= result.count || result[index + 1].role != .user {
                result.insert(Message(role: .user, content: []), at: index + 1)
            }
            let answered = Set(
                result[index + 1].content.compactMap { block -> String? in
                    if case .toolResult(let result) = block { return result.callID }
                    return nil
                })
            let missing = callIDs.filter { !answered.contains($0) }
                .map {
                    ContentBlock.toolResult(
                        ToolResult(callID: $0, content: Self.interruptedNote, isError: true))
                }
            result[index + 1].content.insert(contentsOf: missing, at: 0)
        }
        return result
    }

    /// 補給缺少結果的工具呼叫，模型才知道那一步沒做完
    static let interruptedNote = "（執行中斷，沒有結果）"
}
