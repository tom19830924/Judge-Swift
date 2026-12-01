import Foundation
import SQLite3

/// 傳給 SQL 或從 SQL 讀回來的一個值。只涵蓋 Judge 用得到的型別，BLOB 一律當文字處理。
public enum SQLValue: Sendable, Hashable {
    case int(Int64)
    case double(Double)
    case text(String)
    case null

    public static func int(_ value: Int) -> SQLValue { .int(Int64(value)) }

    /// 有值就照原型別，nil 就是 NULL
    public static func text(_ value: String?) -> SQLValue {
        value.map { SQLValue.text($0) } ?? .null
    }

    public static func int(_ value: Int?) -> SQLValue {
        value.map { SQLValue.int(Int64($0)) } ?? .null
    }

    public var stringValue: String? {
        if case .text(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let value): return Int(value)
        case .double(let value): return Int(value)
        case .text(let value): return Int(value)
        case .null: return nil
        }
    }

    /// 綁到 prepared statement 的第 index 個參數（SQLite 從 1 開始數）
    func bind(to statement: OpaquePointer?, at index: Int32) {
        switch self {
        case .int(let value):
            sqlite3_bind_int64(statement, index, value)
        case .double(let value):
            sqlite3_bind_double(statement, index, value)
        case .text(let value):
            // SQLITE_TRANSIENT：讓 SQLite 自己複製一份，不然字串在 step 之前就被釋放了
            sqlite3_bind_text(statement, index, value, -1, Self.transient)
        case .null:
            sqlite3_bind_null(statement, index)
        }
    }

    private static let transient = unsafeBitCast(
        -1, to: (@convention(c) (UnsafeMutableRawPointer?) -> Void).self)
}

/// 查詢回來的一列。用欄位名稱取值，取不到或型別不符就回 nil，由呼叫端決定怎麼處理。
public struct Row: Sendable, Hashable {
    public var values: [String: SQLValue]

    public init(values: [String: SQLValue]) {
        self.values = values
    }

    public subscript(column: String) -> SQLValue {
        values[column] ?? .null
    }

    public func string(_ column: String) -> String? { self[column].stringValue }
    public func int(_ column: String) -> Int? { self[column].intValue }
}

public enum SQLiteError: Error, CustomStringConvertible {
    case open(path: String, detail: String)
    case query(sql: String, detail: String)

    public var description: String {
        switch self {
        case .open(let path, let detail): return "開不了資料庫 \(path)：\(detail)"
        // SQL 可能很長，訊息裡只留第一行，詳情看 detail
        case .query(let sql, let detail):
            return "SQL 失敗：\(detail)（\(sql.prefix(80)))"
        }
    }
}
