import Foundation
import SQLite3

/// SQLite 的薄包裝：開檔、執行 SQL、prepared statement。
///
/// 這是通用元件，不認識任何應用層的概念。SQLite 的 C API 本身不是執行緒安全的用法友善，
/// 所以包成 actor，所有存取都序列化。
public actor Database {
    private let connection: Connection

    /// 開啟（必要時建立）資料庫檔案。路徑的上層資料夾不存在會一併建出來。
    /// - Parameter path: 檔案路徑，或 `:memory:` 開一個只存在記憶體裡的資料庫（測試用）
    /// - Throws: ``SQLiteError/open(path:detail:)`` 如果檔案開不起來
    public init(path: String) throws {
        if path != ":memory:" {
            let directory = (path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true)
        }
        self.connection = try Connection(path: path)
    }

    private var handle: OpaquePointer? { connection.handle }

    /// 執行一段可能含多個敘述的 SQL，不回傳資料列。建表和 PRAGMA 用這個。
    public func execute(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(handle, sql, nil, nil, &error)
        guard code == SQLITE_OK else {
            let detail = error.map { String(cString: $0) } ?? lastErrorMessage
            sqlite3_free(error)
            throw SQLiteError.query(sql: sql, detail: detail)
        }
    }

    /// 執行一個敘述，不讀取結果。INSERT、UPDATE、DELETE 用這個。
    public func run(_ sql: String, _ parameters: [SQLValue] = []) throws {
        let statement = try prepare(sql, parameters)
        defer { sqlite3_finalize(statement) }
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE || code == SQLITE_ROW else {
            throw SQLiteError.query(sql: sql, detail: lastErrorMessage)
        }
    }

    /// 查詢並取回所有資料列。
    public func query(_ sql: String, _ parameters: [SQLValue] = []) throws -> [Row] {
        let statement = try prepare(sql, parameters)
        defer { sqlite3_finalize(statement) }

        let columns = (0..<sqlite3_column_count(statement)).map {
            String(cString: sqlite3_column_name(statement, $0))
        }
        var rows: [Row] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else {
                throw SQLiteError.query(sql: sql, detail: lastErrorMessage)
            }
            var values: [String: SQLValue] = [:]
            for (index, name) in columns.enumerated() {
                values[name] = Self.value(of: statement, at: Int32(index))
            }
            rows.append(Row(values: values))
        }
        return rows
    }

    /// 一次執行多個敘述，包在同一筆交易裡：中途失敗就整筆回滾。
    ///
    /// 用陣列而不是閉包，是為了不讓呼叫端的程式跨進 actor 內部執行
    /// ——交易期間只能跑這裡的敘述，中間插進別的工作會讓交易涵蓋到不相干的敘述。
    public func transaction(_ statements: [(sql: String, parameters: [SQLValue])]) throws {
        try execute("BEGIN")
        do {
            for statement in statements {
                try run(statement.sql, statement.parameters)
            }
            try execute("COMMIT")
        } catch {
            // 回滾本身失敗也不蓋掉原本的錯誤，原因才是有用的資訊
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// 最後一次 INSERT 產生的 rowid
    public var lastInsertedID: Int64 {
        sqlite3_last_insert_rowid(handle)
    }

    /// 上一個動作是不是撞到 UNIQUE 限制。重試產生 ID 時要分辨這種錯誤。
    public var lastErrorWasConstraint: Bool {
        sqlite3_extended_errcode(handle) & 0xFF == SQLITE_CONSTRAINT
    }

    private var lastErrorMessage: String {
        String(cString: sqlite3_errmsg(handle))
    }

    private func prepare(_ sql: String, _ parameters: [SQLValue]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw SQLiteError.query(sql: sql, detail: lastErrorMessage)
        }
        for (index, parameter) in parameters.enumerated() {
            parameter.bind(to: statement, at: Int32(index + 1))
        }
        return statement
    }

    private static func value(of statement: OpaquePointer?, at index: Int32) -> SQLValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER: return .int(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT: return .double(sqlite3_column_double(statement, index))
        case SQLITE_NULL: return .null
        default:
            guard let text = sqlite3_column_text(statement, index) else { return .null }
            return .text(String(cString: text))
        }
    }
}

/// 持有 SQLite 連線的指標，負責在沒人用的時候關掉。
///
/// 拆成獨立的 class 是因為 actor 的 deinit 不能碰自己的隔離狀態，
/// 而連線的釋放一定要發生。所有存取都經由 ``Database`` 這個 actor，所以實際上仍是序列化的。
final class Connection: @unchecked Sendable {
    let handle: OpaquePointer?

    init(path: String) throws {
        var handle: OpaquePointer?
        let code = sqlite3_open(path, &handle)
        guard code == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "無法開啟"
            sqlite3_close(handle)
            throw SQLiteError.open(path: path, detail: message)
        }
        self.handle = handle
    }

    deinit {
        sqlite3_close(handle)
    }
}
