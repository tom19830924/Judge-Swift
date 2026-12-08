import Foundation
import Foundry
import SQLiteKit

/// 一段對話的基本資料。訊息內容不在這裡，要另外用 ``SessionStore/messages(of:)`` 讀。
///
/// 沒有模型：模型跟著聊天室走、只存在記憶體（見 ``ModelSelection``），換段落不會換模型。
/// 每則訊息是誰產生的記在訊息上。
public struct SessionInfo: Sendable, Hashable {
    /// 格式是 `20261201-160312-ab12`，看 ID 就知道什麼時候開的
    public var id: String
    public var chatID: String
    /// 用第一句話當標題，可以之後改
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String, chatID: String, title: String, createdAt: Date, updatedAt: Date) {
        self.id = id
        self.chatID = chatID
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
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
    /// 只在讀不回紀錄時用。少一則訊息會讓整段對話送不出去，不能默默發生。
    let logger: Logger

    /// 時間一律存 Unix time 毫秒的整數：比字串好比較、好排序，也不受時區格式影響。
    ///
    /// `content` 是通用區塊，任何模型都能用；`raw` 是當時 API 回覆的原文（每個區塊一筆），
    /// 只有 `provider` 和 `model` 都對得上時才送回去。設計見 docs/schema.md。
    static let schema = """
        CREATE TABLE IF NOT EXISTS sessions (
          id TEXT PRIMARY KEY,
          chat_id TEXT NOT NULL,
          title TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS sessions_by_chat ON sessions (chat_id, updated_at);

        CREATE TABLE IF NOT EXISTS messages (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          session_id TEXT NOT NULL REFERENCES sessions (id),
          role TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
          content TEXT NOT NULL,
          raw TEXT,
          provider TEXT,
          model TEXT,
          created_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS messages_by_session ON messages (session_id, id);
        """

    public init(
        path: String, logger: Logger = .silent, now: @escaping @Sendable () -> Date = Date.init
    ) async throws {
        self.database = try Database(path: path)
        self.now = now
        self.logger = logger
        // WAL 讓讀寫不互相擋；foreign_keys 預設是關的，要自己開
        try await database.execute("PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;")
        try await database.execute(Self.schema)
    }

    /// 開一段新對話。同一秒開兩段才可能撞 ID，撞了就換一組亂碼重試。
    public func createSession(chatID: String, title: String) async throws -> SessionInfo {
        for attempt in 1...5 {
            let timestamp = now()
            let info = SessionInfo(
                id: Self.makeID(at: timestamp), chatID: chatID, title: title,
                createdAt: timestamp, updatedAt: timestamp)
            do {
                try await database.run(
                    """
                    INSERT INTO sessions (id, chat_id, title, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    [
                        .text(info.id), .text(chatID), .text(title),
                        .int(Self.milliseconds(timestamp)), .int(Self.milliseconds(timestamp)),
                    ])
                return info
            } catch {
                guard attempt < 5, await database.lastErrorWasConstraint else { throw error }
            }
        }
        throw RuntimeError.message("開新對話失敗：產生不出沒被用過的 ID")
    }

    /// 存一則訊息並更新這段對話的最後活動時間，兩件事在同一筆交易裡完成。
    /// - Throws: ``SQLiteError`` 如果寫入失敗
    public func append(_ message: Message, to sessionID: String) async throws {
        let timestamp = Self.milliseconds(now())
        try await database.transaction([
            (
                """
                INSERT INTO messages (session_id, role, content, raw, provider, model, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    .text(sessionID), .text(message.role.rawValue), .text(try Self.encode(message.content)),
                    .text(try message.raw.map(Self.encode)), .text(message.provider), .text(message.model),
                    .int(timestamp),
                ]
            ),
            ("UPDATE sessions SET updated_at = ? WHERE id = ?", [.int(timestamp), .text(sessionID)]),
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
            "SELECT id, role, content, raw, provider, model FROM messages WHERE session_id = ? ORDER BY id",
            [.text(sessionID)])
        var messages: [Message] = []
        for row in rows {
            guard var message = Self.message(row) else {
                // 解不開通常代表格式換過或資料壞了。少掉的若是工具呼叫，
                // 後面的工具結果就會變成孤兒，整段對話送出去會被 API 拒絕——
                // 孤兒在 repaired 會被清掉，但「為什麼少了一則」只有這裡講得出來。
                logger.log(
                    tag: "store", "對話 \(sessionID) 的第 \(row.int("id") ?? -1) 則訊息解不開，略過")
                continue
            }
            // 原文解不開只是那則送不回原文，退回通用格式照樣能用，不用整則丟掉
            if let text = row.string("raw") {
                message.raw = try? Self.decodeRaw(text)
                if message.raw == nil {
                    logger.log(
                        tag: "store", "對話 \(sessionID) 的第 \(row.int("id") ?? -1) 則訊息原文解不開，改用通用格式")
                }
            }
            messages.append(message)
        }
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

    /// 存進資料庫的時間：Unix time 毫秒
    static func milliseconds(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func date(milliseconds: Int?) -> Date? {
        milliseconds.map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }

    static func encode(_ content: [ContentBlock]) throws -> String {
        let data = try JSONEncoder().encode(content)
        return String(decoding: data, as: UTF8.self)
    }

    /// 原文陣列：沒有原文的區塊在那個位置存 null，位置才對得上
    static func encode(_ raw: [JSONValue?]) throws -> String {
        String(decoding: try JSONEncoder().encode(raw.map { $0 ?? .null }), as: UTF8.self)
    }

    static func decodeRaw(_ text: String) throws -> [JSONValue?] {
        // 要明寫 Optional.none：JSONValue 自己也吃 nil 字面值，直接寫 nil 會變成 JSONValue.null
        try JSONDecoder().decode([JSONValue].self, from: Data(text.utf8)).map {
            $0 == .null ? JSONValue?.none : $0
        }
    }

    static func info(_ row: Row) -> SessionInfo? {
        guard
            let id = row.string("id"), let chatID = row.string("chat_id"),
            let title = row.string("title"),
            let createdAt = date(milliseconds: row.int("created_at")),
            let updatedAt = date(milliseconds: row.int("updated_at"))
        else { return nil }
        return SessionInfo(id: id, chatID: chatID, title: title, createdAt: createdAt, updatedAt: updatedAt)
    }

    /// 解不開的訊息直接略過：少一則總比整段對話讀不出來好。原文另外解（見 ``messages(of:)``）
    static func message(_ row: Row) -> Message? {
        guard
            let role = row.string("role").flatMap(Message.Role.init),
            let content = row.string("content").flatMap({ try? decode($0) })
        else { return nil }
        return Message(
            role: role, content: content, provider: row.string("provider"), model: row.string("model"))
    }

    static func decode(_ json: String) throws -> [ContentBlock] {
        try JSONDecoder().decode([ContentBlock].self, from: Data(json.utf8))
    }

    /// 讓讀回來的對話符合 Messages API 的規則：
    /// - 沒有對應呼叫的工具結果（孤兒）要丟掉
    /// - 連續的同一角色合併成一則（記憶體裡本來就是合併的，資料庫是分開存的）
    /// - 工具呼叫一定要有對應的結果（跑到一半當機就會缺），缺的補上「中斷」
    ///
    /// 順序不能換：孤兒要先清掉，清完可能空掉一則訊息，角色才會需要重新合併。
    static func repaired(_ messages: [Message]) -> [Message] {
        var result = merged(withoutOrphanResults(messages))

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

    /// 丟掉沒有對應呼叫的工具結果。
    ///
    /// 前一則 assistant 解不開被略過時，它的結果就成了孤兒，送出去 API 會整個請求拒絕。
    /// 只認「緊鄰的前一則 assistant」發出的呼叫：Messages API 本來就要求結果要緊接在呼叫之後。
    /// 清完變成空的訊息也要丟，空 content 一樣會被拒絕。
    static func withoutOrphanResults(_ messages: [Message]) -> [Message] {
        var result: [Message] = []
        for message in messages {
            guard message.role == .user else {
                result.append(message)
                continue
            }
            let callIDs = Set(result.last?.toolCalls.map(\.id) ?? [])
            let kept = message.content.filter { block in
                if case .toolResult(let value) = block { return callIDs.contains(value.callID) }
                return true
            }
            if !kept.isEmpty { result.append(Message(role: .user, content: kept)) }
        }
        return result
    }

    /// 連續的同一角色合併成一則，維持用戶與模型交替
    static func merged(_ messages: [Message]) -> [Message] {
        var result: [Message] = []
        for message in messages {
            if result.last?.role == message.role {
                result[result.count - 1].merge(message)
            } else {
                result.append(message)
            }
        }
        return result
    }
}
