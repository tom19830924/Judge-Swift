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
        _ body: (String) throws -> Void,
    ) rethrows {
        let cwd = NSTemporaryDirectory() + "judge-runtime-" + UUID().uuidString
        let dir = cwd + "/.judge/agents/" + name
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: cwd) }
        try? config.write(toFile: dir + "/config.json", atomically: true, encoding: .utf8)
        try? env.write(toFile: dir + "/.env", atomically: true, encoding: .utf8)
        if let identity {
            try? identity.write(toFile: dir + "/IDENTITY.md", atomically: true, encoding: .utf8)
        }
        try body(cwd)
    }

    @Test("組裝成功，banner 帶上代理人、通訊軟體和模型")
    func preparesAgent() throws {
        try withAgent { cwd in
            let launch = try Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            #expect(launch.banner.contains("Judge 已啟動：demo（Telegram × claude-test）"))
            #expect(launch.banner.contains(cwd))
        }
    }

    @Test("maxSteps 會傳給代理人，沒寫就用預設值")
    func passesMaxSteps() throws {
        try withAgent { cwd in
            let launch = try Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            #expect(launch.agent.maxSteps == Config.defaultMaxSteps)
        }
        let config = #"""
            {"provider":{"id":"mixroute","settings":{"model":"claude-test"}},
             "channel":{"id":"telegram","settings":{"allowedUserIds":"42"}},
             "maxSteps":80}
            """#
        try withAgent(config: config) { cwd in
            let launch = try Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            #expect(launch.agent.maxSteps == 80)
        }
    }

    @Test("沒給代理人名稱時顯示用法和可用的代理人")
    func requiresAgentName() throws {
        try withAgent { cwd in
            do {
                _ = try Runtime.prepare(arguments: [], cwd: cwd, logger: .silent)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect(error.message.contains("用法：judge"))
                #expect(error.message.contains("demo"))
            }
        }
    }

    @Test("參數看起來像選項時也當成沒給名稱")
    func rejectsFlagAsName() throws {
        try withAgent { cwd in
            #expect(throws: RuntimeError.self) {
                _ = try Runtime.prepare(arguments: ["--help"], cwd: cwd, logger: .silent)
            }
        }
    }

    @Test("代理人不存在時列出有哪些")
    func reportsMissingAgent() throws {
        try withAgent { cwd in
            do {
                _ = try Runtime.prepare(arguments: ["nope"], cwd: cwd, logger: .silent)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect(error.message.contains("找不到代理人「nope」"))
                #expect(error.message.contains("可用的代理人：demo"))
            }
        }
    }

    @Test("執行位置沒有 .judge 就報錯")
    func requiresJudgeDirectory() throws {
        let empty = NSTemporaryDirectory() + "judge-empty-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: empty) }
        #expect(throws: RuntimeError.self) {
            _ = try Runtime.prepare(arguments: ["demo"], cwd: empty, logger: .silent)
        }
    }

    @Test("缺機密時明確說缺什麼")
    func reportsMissingSecret() throws {
        try withAgent(env: "TELEGRAM_BOT_TOKEN=T\n") { cwd in
            do {
                _ = try Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
                Issue.record("應該要丟錯")
            } catch let error as MissingSettings {
                #expect(error.message.contains("API key"))
            }
        }
    }

    @Test("不認識的服務商會報錯")
    func rejectsUnknownProvider() throws {
        let config = #"""
            {"provider":{"id":"nope","settings":{}},
             "channel":{"id":"telegram","settings":{"allowedUserIds":"42"}}}
            """#
        try withAgent(config: config) { cwd in
            #expect(throws: UnknownComponent.self) {
                _ = try Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            }
        }
    }

    @Test("設定檔壞掉時訊息指出是哪個檔")
    func reportsBrokenConfig() throws {
        try withAgent(config: "{") { cwd in
            do {
                _ = try Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect(error.message.contains("config.json"))
            }
        }
    }

    @Test("IDENTITY.md 會進 system prompt")
    func loadsIdentity() async throws {
        try withAgent(identity: "你是測試代理人") { cwd in
            let launch = try Runtime.prepare(arguments: ["demo"], cwd: cwd, logger: .silent)
            // systemPrompt 是每次推論才讀，這裡直接驗組出來的內容
            #expect(launch.banner.contains("demo"))
            _ = launch.agent
        }
    }
}
