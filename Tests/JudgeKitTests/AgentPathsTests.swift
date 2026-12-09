import Foundation
import Testing

@testable import JudgeKit

@Suite("代理人路徑")
struct AgentPathsTests {
    func withTempDir(_ body: (String) throws -> Void) rethrows {
        let dir = NSTemporaryDirectory() + "judge-test-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try body(dir)
    }

    @Test("代理人路徑由 home 和名稱組出來")
    func buildsAgentPaths() throws {
        let paths = try AgentPaths(home: "/tmp/.judge", name: "dev")
        #expect(paths.dir == "/tmp/.judge/dev")
        #expect(paths.config == "/tmp/.judge/dev/config.json")
        #expect(paths.env == "/tmp/.judge/dev/.env")
        #expect(paths.identity == "/tmp/.judge/dev/IDENTITY.md")
        #expect(paths.pid == "/tmp/.judge/dev/judge.pid")
    }

    @Test("不合法的代理人名稱會被擋掉")
    func rejectsBadAgentName() {
        // `.` 開頭的名稱留給共用的東西，也會被擋
        for name in ["", "a/b", "..", ".", ".shared"] {
            #expect(throws: RuntimeError.self) { try AgentPaths(home: "/tmp", name: name) }
        }
    }

    @Test("用執行位置的 .judge")
    func homeFromCurrentDirectory() throws {
        try withTempDir { dir in
            try FileManager.default.createDirectory(
                atPath: dir + "/.judge", withIntermediateDirectories: true)
            #expect(try AgentPaths.resolveHome(cwd: dir) == dir + "/.judge")
        }
    }

    @Test("執行位置沒有 .judge 就報錯，不會去別的地方找")
    func failsWithoutLocalJudge() throws {
        try withTempDir { dir in
            do {
                _ = try AgentPaths.resolveHome(cwd: dir)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect("\(error)".contains(dir))
            }
        }
    }

    @Test(".judge 是檔案而不是資料夾時也算沒有")
    func rejectsJudgeFile() throws {
        try withTempDir { dir in
            try "x".write(toFile: dir + "/.judge", atomically: true, encoding: .utf8)
            #expect(throws: RuntimeError.self) {
                _ = try AgentPaths.resolveHome(cwd: dir)
            }
        }
    }

    @Test("列出 .judge 底下有 config.json 的資料夾，檔案、. 開頭和空的資料夾都不算")
    func listsAgents() throws {
        try withTempDir { dir in
            for name in ["alpha", "beta", ".shared", "empty"] {
                try FileManager.default.createDirectory(
                    atPath: dir + "/" + name, withIntermediateDirectories: true)
                // 沒有 config.json 的資料夾（empty）不算代理人
                if name != "empty" {
                    try "{}".write(toFile: dir + "/\(name)/config.json", atomically: true, encoding: .utf8)
                }
            }
            try "x".write(toFile: dir + "/note.txt", atomically: true, encoding: .utf8)
            #expect(AgentPaths.listAgents(home: dir) == ["alpha", "beta"])
        }
    }
}
