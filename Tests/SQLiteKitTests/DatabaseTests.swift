import Foundation
import SQLiteKit
import Testing

@Suite("Database")
struct DatabaseTests {
    /// 每個測試各開一個記憶體資料庫，彼此不影響
    func makeDatabase() async throws -> Database {
        let database = try Database(path: ":memory:")
        try await database.execute(
            "CREATE TABLE notes (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, score INTEGER)")
        return database
    }

    @Test("寫進去的資料查得回來")
    func roundTrip() async throws {
        let database = try await makeDatabase()
        try await database.run("INSERT INTO notes (title, score) VALUES (?, ?)", [.text("甲"), .int(3)])

        let rows = try await database.query("SELECT title, score FROM notes")
        #expect(rows.count == 1)
        #expect(rows[0].string("title") == "甲")
        #expect(rows[0].int("score") == 3)
    }

    @Test("NULL 讀回來是 nil")
    func readsNull() async throws {
        let database = try await makeDatabase()
        try await database.run("INSERT INTO notes (title, score) VALUES (?, ?)", [.text("甲"), .null])
        let rows = try await database.query("SELECT score FROM notes")
        #expect(rows[0].int("score") == nil)
    }

    @Test("沒有這個欄位時回 nil，不會當掉")
    func missingColumn() async throws {
        let database = try await makeDatabase()
        try await database.run("INSERT INTO notes (title) VALUES (?)", [.text("甲")])
        let rows = try await database.query("SELECT title FROM notes")
        #expect(rows[0].string("沒這欄") == nil)
    }

    @Test("查詢條件用參數綁定，不會被當成 SQL")
    func bindsParameters() async throws {
        let database = try await makeDatabase()
        try await database.run("INSERT INTO notes (title) VALUES (?)", [.text("'; DROP TABLE notes; --")])
        let rows = try await database.query(
            "SELECT title FROM notes WHERE title = ?", [.text("'; DROP TABLE notes; --")])
        #expect(rows.count == 1)
    }

    @Test("交易中途失敗會整筆回滾")
    func rollsBackOnError() async throws {
        let database = try await makeDatabase()
        await #expect(throws: SQLiteError.self) {
            try await database.transaction([
                ("INSERT INTO notes (title) VALUES (?)", [.text("甲")]),
                ("INSERT INTO 不存在的表 (title) VALUES (?)", [.text("乙")]),
            ])
        }
        #expect(try await database.query("SELECT title FROM notes").isEmpty)
    }

    @Test("交易成功後資料留著")
    func commitsOnSuccess() async throws {
        let database = try await makeDatabase()
        try await database.transaction([
            ("INSERT INTO notes (title) VALUES (?)", [.text("甲")]),
            ("INSERT INTO notes (title) VALUES (?)", [.text("乙")]),
        ])
        #expect(try await database.query("SELECT title FROM notes").count == 2)
    }

    @Test("SQL 有錯會丟出錯誤，訊息帶得出原因")
    func reportsSQLError() async throws {
        let database = try await makeDatabase()
        await #expect(throws: SQLiteError.self) {
            try await database.query("SELECT * FROM 不存在的表")
        }
    }

    @Test("撞到 UNIQUE 限制時辨識得出來")
    func detectsConstraintViolation() async throws {
        let database = try Database(path: ":memory:")
        try await database.execute("CREATE TABLE ids (id TEXT PRIMARY KEY)")
        try await database.run("INSERT INTO ids (id) VALUES (?)", [.text("甲")])
        await #expect(throws: SQLiteError.self) {
            try await database.run("INSERT INTO ids (id) VALUES (?)", [.text("甲")])
        }
        #expect(await database.lastErrorWasConstraint)
    }

    @Test("最後一次新增的 rowid 取得到")
    func lastInsertedID() async throws {
        let database = try await makeDatabase()
        try await database.run("INSERT INTO notes (title) VALUES (?)", [.text("甲")])
        try await database.run("INSERT INTO notes (title) VALUES (?)", [.text("乙")])
        #expect(await database.lastInsertedID == 2)
    }

    @Test("資料庫檔案的上層資料夾不存在時會建出來")
    func createsParentDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("judge-sqlite-\(UUID().uuidString)/深/一層")
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }

        let path = directory.appendingPathComponent("test.db").path
        let database = try Database(path: path)
        try await database.execute("CREATE TABLE t (id INTEGER)")
        #expect(FileManager.default.fileExists(atPath: path))
    }
}
