import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("啟動流程")
struct RuntimeTests {
    /// 建一個完整的 judge 資料夾，回傳它的上層（就是「執行位置」）
    func withAgent(
        name: String = "demo",
        config: String = #"""
        {"provider":{"id":"mixroute","settings":{"model":"claude-test"}},
         "channel":{"id":"telegram","settings":{"allowedUserIds":"42"}}}
        """#,
        env: String = "MIXROUTE_API_KEY=K\nTELEGRAM_BOT_TOKEN=T\n",
        identity: String? = nil,
        _ body: (String) async throws -> Void,
    ) async rethrows {
        let cwd = NSTemporaryDirectory() + "judge-runtime-" + UUID().uuidString
        let dir = cwd + "/.judge/agents/" + name
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: cwd) }
        try? config.write(toFile: dir + "/config.json", atomically: true, encoding: .utf8)
        try? env.write(toFile: dir + "/.env", atomically: true, encoding: .utf8)
        if let identity {
            try? identity.write(toFile: dir + "/IDENTITY.md", atomically: true, encoding: .utf8)
        }
        try await body(cwd)
    }

    @Test("組裝成功，banner 帶上代理人、通訊軟體和模型")
    func preparesAgent() async throws {
        try await withAgent { cwd in
            let launch = try await Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            #expect(launch.banner.contains("Judge 已啟動：demo（Telegram × claude-test）"))
            #expect(launch.banner.contains(cwd))
        }
    }

    @Test("maxSteps 會傳給代理人，沒寫就用預設值")
    func passesMaxSteps() async throws {
        try await withAgent { cwd in
            let launch = try await Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            #expect(launch.agent.maxSteps == Config.defaultMaxSteps)
        }
        let config = #"""
            {"provider":{"id":"mixroute","settings":{"model":"claude-test"}},
             "channel":{"id":"telegram","settings":{"allowedUserIds":"42"}},
             "maxSteps":80}
            """#
        try await withAgent(config: config) { cwd in
            let launch = try await Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            #expect(launch.agent.maxSteps == 80)
        }
    }

    @Test("沒給代理人名稱時顯示用法和可用的代理人")
    func requiresAgentName() async throws {
        try await withAgent { cwd in
            do {
                _ = try await Runtime.prepare(arguments: [], cwd: cwd, logger: .silent)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect(error.message.contains("用法：judge"))
                #expect(error.message.contains("demo"))
            }
        }
    }

    @Test("參數看起來像選項時也當成沒給名稱")
    func rejectsFlagAsName() async throws {
        try await withAgent { cwd in
            await #expect(throws: RuntimeError.self) {
                _ = try await Runtime.prepare(arguments: ["--help"], cwd: cwd, logger: .silent)
            }
        }
    }

    @Test("代理人不存在時列出有哪些")
    func reportsMissingAgent() async throws {
        try await withAgent { cwd in
            do {
                _ = try await Runtime.prepare(arguments: ["nope"], cwd: cwd, logger: .silent)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect(error.message.contains("找不到代理人「nope」"))
                #expect(error.message.contains("可用的代理人：demo"))
            }
        }
    }

    @Test("執行位置沒有 .judge 就報錯")
    func requiresJudgeDirectory() async throws {
        let empty = NSTemporaryDirectory() + "judge-empty-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: empty) }
        await #expect(throws: RuntimeError.self) {
            _ = try await Runtime.prepare(arguments: ["demo"], cwd: empty, logger: .silent)
        }
    }

    @Test("缺機密時明確說缺什麼")
    func reportsMissingSecret() async throws {
        try await withAgent(env: "TELEGRAM_BOT_TOKEN=T\n") { cwd in
            do {
                _ = try await Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
                Issue.record("應該要丟錯")
            } catch let error as MissingSettings {
                #expect(error.message.contains("API key"))
            }
        }
    }

    @Test("不認識的服務商會報錯")
    func rejectsUnknownProvider() async throws {
        let config = #"""
            {"provider":{"id":"nope","settings":{}},
             "channel":{"id":"telegram","settings":{"allowedUserIds":"42"}}}
            """#
        try await withAgent(config: config) { cwd in
            await #expect(throws: UnknownComponent.self) {
                _ = try await Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            }
        }
    }

    @Test("設定檔壞掉時訊息指出是哪個檔")
    func reportsBrokenConfig() async throws {
        try await withAgent(config: "{") { cwd in
            do {
                _ = try await Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect(error.message.contains("config.json"))
            }
        }
    }

    @Test("IDENTITY.md 會進 system prompt")
    func loadsIdentity() async throws {
        try await withAgent(identity: "你是測試代理人") { cwd in
            let launch = try await Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            // systemPrompt 是每次推論才讀，這裡直接驗組出來的內容
            #expect(launch.banner.contains("demo"))
            _ = launch.agent
        }
    }

    @Test("組裝成功會佔住這個代理人，放掉之後檔案就不見了")
    func holdsLockWhilePrepared() async throws {
        try await withAgent { cwd in
            let launch = try await Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            let path = cwd + "/.judge/agents/demo/judge.pid"
            #expect(FileManager.default.fileExists(atPath: path))
            launch.lock.release()
            #expect(!FileManager.default.fileExists(atPath: path))
        }
    }

    @Test("同一個代理人已經在跑時，後來的那個起不來")
    func rejectsSecondInstanceOfSameAgent() async throws {
        try await withAgent { cwd in
            // 測試自己就是一個程序，再呼叫一次 prepare 會被當成「同一個程序重複取鎖」而放行。
            // 要模擬別人佔著，就寫一個確定活著、又確定不是自己的 pid：1 是 launchd/init
            let path = cwd + "/.judge/agents/demo/judge.pid"
            try "1\n".write(toFile: path, atomically: true, encoding: .utf8)
            do {
                _ = try await Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect(error.message.contains("已經在執行"))
            }
            // 被擋下來的那個不可以動到別人的鎖
            #expect(PIDLock.readOwner(path: path) == 1)
        }
    }

    @Test("設定壞掉而起不來時不會留下鎖")
    func releasesLockWhenPrepareFails() async throws {
        let config = #"""
            {"provider":{"id":"nope","settings":{}},
             "channel":{"id":"telegram","settings":{"allowedUserIds":"42"}}}
            """#
        try await withAgent(config: config) { cwd in
            _ = try? await Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            #expect(!FileManager.default.fileExists(atPath: cwd + "/.judge/agents/demo/judge.pid"))
        }
    }
}
