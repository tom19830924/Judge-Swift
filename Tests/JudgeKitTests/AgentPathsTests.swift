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
        #expect(paths.dir == "/tmp/.judge/agents/dev")
        #expect(paths.config == "/tmp/.judge/agents/dev/config.json")
        #expect(paths.env == "/tmp/.judge/agents/dev/.env")
        #expect(paths.identity == "/tmp/.judge/agents/dev/IDENTITY.md")
        #expect(paths.pid == "/tmp/.judge/agents/dev/judge.pid")
    }

    @Test("不合法的代理人名稱會被擋掉")
    func rejectsBadAgentName() {
        for name in ["", "a/b", "..", "."] {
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

    @Test("列出代理人資料夾裡的代理人")
    func listsAgents() throws {
        try withTempDir { dir in
            for name in ["alpha", "beta"] {
                try FileManager.default.createDirectory(
                    atPath: dir + "/agents/" + name, withIntermediateDirectories: true)
            }
            try "x".write(toFile: dir + "/agents/note.txt", atomically: true, encoding: .utf8)
            #expect(AgentPaths.listAgents(home: dir) == ["alpha", "beta"])
        }
    }
}
