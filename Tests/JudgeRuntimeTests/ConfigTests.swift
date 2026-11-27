import Foundation
import Testing

@testable import JudgeRuntime

@Suite("設定與路徑")
struct ConfigTests {
    func withTempDir(_ body: (String) throws -> Void) rethrows {
        let dir = NSTemporaryDirectory() + "judge-test-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try body(dir)
    }

    @Test("讀得出 provider 和 channel 設定")
    func loadsConfig() throws {
        try withTempDir { dir in
            let path = dir + "/config.json"
            try #"{"provider":{"id":"mixroute","settings":{"model":"m"}},"channel":{"id":"telegram","settings":{"allowedUserIds":"1"}}}"#
                .write(toFile: path, atomically: true, encoding: .utf8)
            let config = try Config.load(from: path)
            #expect(config.provider.id == "mixroute")
            #expect(try config.setting(\.provider, "model") == "m")
            #expect(try config.setting(\.channel, "allowedUserIds") == "1")
        }
    }

    @Test("缺設定值時用預設值，沒預設值就報錯")
    func settingFallback() throws {
        let config = Config(
            provider: .init(id: "mixroute", settings: [:]), channel: .init(id: "telegram"))
        #expect(try config.setting(\.provider, "baseUrl", default: "https://x") == "https://x")
        #expect(throws: RuntimeError.self) { try config.setting(\.provider, "model") }
    }

    @Test("檔案不存在或格式壞掉時訊息講清楚哪個檔")
    func reportsBadConfig() throws {
        try withTempDir { dir in
            #expect(throws: RuntimeError.self) { try Config.load(from: dir + "/nope.json") }
            let path = dir + "/config.json"
            try "{".write(toFile: path, atomically: true, encoding: .utf8)
            do {
                _ = try Config.load(from: path)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect("\(error)".contains("config.json"))
            }
        }
    }

    @Test("代理人路徑由 home 和名稱組出來")
    func buildsAgentPaths() throws {
        let paths = try AgentPaths(home: "/tmp/.judge", name: "dev")
        #expect(paths.dir == "/tmp/.judge/agents/dev")
        #expect(paths.config == "/tmp/.judge/agents/dev/config.json")
        #expect(paths.env == "/tmp/.judge/agents/dev/.env")
        #expect(paths.identity == "/tmp/.judge/agents/dev/IDENTITY.md")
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
            #expect(try AgentPaths.resolveHome(cwd: dir, environment: [:]) == dir + "/.judge")
        }
    }

    @Test("執行位置沒有 .judge 就報錯，不會去家目錄找")
    func failsWithoutLocalJudge() throws {
        try withTempDir { dir in
            do {
                _ = try AgentPaths.resolveHome(cwd: dir, environment: ["HOME": "/me"])
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect("\(error)".contains(dir))
            }
        }
    }

    @Test("JUDGE_HOME 優先於執行位置的 .judge")
    func homeFromEnvironment() throws {
        try withTempDir { dir in
            try FileManager.default.createDirectory(
                atPath: dir + "/.judge", withIntermediateDirectories: true)
            try FileManager.default.createDirectory(
                atPath: dir + "/custom", withIntermediateDirectories: true)
            let home = try AgentPaths.resolveHome(
                cwd: dir, environment: ["JUDGE_HOME": dir + "/custom"])
            #expect(home == dir + "/custom")
        }
    }

    @Test("JUDGE_HOME 的相對路徑以執行位置為基準")
    func relativeEnvironmentHome() throws {
        try withTempDir { dir in
            try FileManager.default.createDirectory(
                atPath: dir + "/other", withIntermediateDirectories: true)
            #expect(try AgentPaths.resolveHome(cwd: dir, environment: ["JUDGE_HOME": "other"]) == dir + "/other")
        }
    }

    @Test("JUDGE_HOME 指到不存在的地方會報錯，不會默默換位置")
    func rejectsMissingEnvironmentHome() throws {
        try withTempDir { dir in
            try FileManager.default.createDirectory(
                atPath: dir + "/.judge", withIntermediateDirectories: true)
            #expect(throws: RuntimeError.self) {
                _ = try AgentPaths.resolveHome(cwd: dir, environment: ["JUDGE_HOME": dir + "/nope"])
            }
        }
    }

    @Test(".judge 是檔案而不是資料夾時也算沒有")
    func rejectsJudgeFile() throws {
        try withTempDir { dir in
            try "x".write(toFile: dir + "/.judge", atomically: true, encoding: .utf8)
            #expect(throws: RuntimeError.self) {
                _ = try AgentPaths.resolveHome(cwd: dir, environment: [:])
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
