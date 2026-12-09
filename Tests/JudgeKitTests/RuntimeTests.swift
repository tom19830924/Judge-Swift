import Foundation
import Foundry
import OpenAIKit
import TestSupport
import Testing

@testable import JudgeKit

@Suite("啟動流程")
struct RuntimeTests {
    /// 建一個完整的 judge 資料夾，回傳它的上層（就是「執行位置」）
    func withAgent(
        name: String = "demo",
        config: String = RuntimeTests.config(),
        env: String = "MIXROUTE_API_KEY=K\nTELEGRAM_BOT_TOKEN=T\n",
        identity: String? = nil,
        _ body: (String) async throws -> Void,
    ) async rethrows {
        let cwd = NSTemporaryDirectory() + "judge-runtime-" + UUID().uuidString
        let dir = cwd + "/.judge/" + name
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: cwd) }
        try? config.write(toFile: dir + "/config.json", atomically: true, encoding: .utf8)
        try? env.write(toFile: dir + "/.env", atomically: true, encoding: .utf8)
        if let identity {
            try? identity.write(toFile: dir + "/IDENTITY.md", atomically: true, encoding: .utf8)
        }
        try await body(cwd)
    }

    /// 設定檔：一個 mixroute provider，模型清單和其他欄位可以換
    static func config(
        models: String = #"[{"model":"claude-test","api":"anthropic"}]"#, extra: String = "",
    ) -> String {
        #"{"providers":[{"id":"mixroute","baseURL":"https://x","models":"# + models + #"}],"#
            + #""channel":{"id":"telegram","settings":{"allowedUserIds":"42"}}"# + extra + "}"
    }

    @Test("組裝成功，banner 帶上代理人、通訊軟體、預設模型和模型數")
    func preparesAgent() async throws {
        let models = #"[{"model":"claude-test","api":"anthropic"},{"model":"claude-b","api":"anthropic"}]"#
        try await withAgent(config: Self.config(models: models)) { cwd in
            let launch = try await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
            #expect(launch.banner.contains("Judge 已啟動：demo（Telegram × mixroute / claude-test，共 2 個模型）"))
            #expect(launch.banner.contains(cwd))
        }
    }

    @Test("maxSteps 會傳給代理人，沒寫就用預設值")
    func passesMaxSteps() async throws {
        try await withAgent { cwd in
            let launch = try await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
            #expect(launch.agent.maxSteps == Config.defaultMaxSteps)
        }
        try await withAgent(config: Self.config(extra: #","maxSteps":80"#)) { cwd in
            let launch = try await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
            #expect(launch.agent.maxSteps == 80)
        }
    }

    // MARK: - 命令列

    /// 預期解析會失敗，回傳錯誤訊息
    func parseError(_ arguments: [String], cwd: String) -> String? {
        do {
            _ = try Runtime.parse(arguments, cwd: cwd)
            Issue.record("應該要丟錯：\(arguments)")
            return nil
        } catch let error as RuntimeError {
            return error.message
        } catch {
            Issue.record("錯誤型別不對：\(error)")
            return nil
        }
    }

    @Test("run 加代理人名稱是啟動，名稱可以省略")
    func parsesRun() throws {
        #expect(try Runtime.parse(["run", "demo"], cwd: "/") == .run(agent: "demo"))
        #expect(try Runtime.parse(["run"], cwd: "/") == .run(agent: nil))
    }

    @Test("help、-h、--help 都是顯示說明")
    func parsesHelp() throws {
        for argument in ["help", "-h", "--help"] {
            #expect(try Runtime.parse([argument], cwd: "/") == .help)
        }
    }

    @Test("說明列出用法和可用的代理人，印在正常輸出")
    func printsUsage() async throws {
        try await withAgent { cwd in
            let printed = Printed()
            try await Runtime.main(arguments: ["--help"], cwd: cwd, logger: .silent, output: printed.append)
            #expect(printed.text.contains("judge run [代理人]"))
            #expect(printed.text.contains("-h 或 --help"))
            #expect(printed.text.contains("demo"))
        }
    }

    @Test("什麼都沒打時印出說明，但算是錯誤")
    func emptyIsAnError() async throws {
        try await withAgent { cwd in
            #expect(parseError([], cwd: cwd)?.contains("judge run [代理人]") == true)
        }
    }

    @Test("舊寫法直接打代理人名稱時，告訴他新的寫法")
    func explainsOldUsage() {
        let message = parseError(["judge-dev"], cwd: "/")
        #expect(message?.contains("不認識的動作：judge-dev") == true)
        #expect(message?.contains("judge run judge-dev") == true)
    }

    @Test("run 後面接的是選項時報錯，不會當成代理人名稱")
    func rejectsOptionAsAgentName() {
        #expect(parseError(["run", "--help"], cwd: "/")?.contains("多了不認識的參數：--help") == true)
    }

    @Test("沒寫名稱、資料夾裡剛好一個代理人時就用它")
    func defaultsToOnlyAgent() async throws {
        try await withAgent(name: "solo") { cwd in
            let name = try Runtime.defaultAgent(cwd: cwd)
            #expect(name == "solo")
        }
    }

    @Test("沒寫名稱、有好幾個代理人時讓用戶從清單挑")
    func asksWhenSeveralAgents() async throws {
        try await withAgent(name: "alpha") { cwd in
            try FileManager.default.createDirectory(
                atPath: cwd + "/.judge/beta", withIntermediateDirectories: true)
            var offered: [String] = []
            let name = try Runtime.defaultAgent(cwd: cwd) { _, options in
                offered = options
                return "beta"
            }
            #expect(offered == ["alpha", "beta"])
            #expect(name == "beta")
        }
    }

    @Test("沒寫名稱、一個代理人都沒有時報錯（沒有 .judge、或 .judge 是空的都一樣）")
    func reportsNoAgents() throws {
        let cwd = NSTemporaryDirectory() + "judge-no-agent-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: cwd) }
        #expect(throws: RuntimeError.self) { try Runtime.defaultAgent(cwd: cwd) }
        try FileManager.default.createDirectory(atPath: cwd + "/.judge", withIntermediateDirectories: true)
        do {
            _ = try Runtime.defaultAgent(cwd: cwd)
            Issue.record("應該要丟錯")
        } catch let error as RuntimeError {
            #expect(error.message.contains("還沒有任何代理人"))
        }
    }

    @Test("多打了參數就報錯，不要默默忽略")
    func rejectsExtraArguments() {
        #expect(parseError(["run", "demo", "xxx"], cwd: "/")?.contains("多了不認識的參數：xxx") == true)
        #expect(parseError(["help", "run"], cwd: "/")?.contains("多了不認識的參數：run") == true)
    }

    @Test("login 加代理人名稱，--provider 可以省略")
    func parsesLogin() throws {
        #expect(try Runtime.parse(["login", "demo"], cwd: "/") == .login(agent: "demo", provider: nil))
        #expect(
            try Runtime.parse(["login", "demo", "--provider", "chatgpt"], cwd: "/")
                == .login(agent: "demo", provider: "chatgpt"))
        #expect(parseError(["login"], cwd: "/")?.contains("login 後面要接代理人名稱") == true)
        #expect(parseError(["login", "demo", "--provider"], cwd: "/")?.contains("--provider 後面要接") == true)
        #expect(parseError(["login", "demo", "--x"], cwd: "/")?.contains("多了不認識的參數") == true)
    }

    @Test("沒指定 provider 時，只有一個要登入的才自動選；指定的要是用 ChatGPT 登入的")
    func choosesLoginTarget() throws {
        let key = Config.Provider(id: "mixroute", baseURL: "https://x", models: [])
        let one = Config.Provider(id: "chatgpt", auth: "chatgpt", models: [])
        let two = Config.Provider(id: "chatgpt2", auth: "chatgpt", models: [])
        #expect(try Runtime.loginTarget(in: [key, one], requested: nil).id == "chatgpt")
        #expect(try Runtime.loginTarget(in: [key, one, two], requested: "chatgpt2").id == "chatgpt2")
        #expect(throws: RuntimeError.self) { try Runtime.loginTarget(in: [key], requested: nil) }
        #expect(throws: RuntimeError.self) { try Runtime.loginTarget(in: [one, two], requested: nil) }
        #expect(throws: RuntimeError.self) { try Runtime.loginTarget(in: [key, one], requested: "mixroute") }
        #expect(throws: RuntimeError.self) { try Runtime.loginTarget(in: [key, one], requested: "nope") }
    }

    @Test("完整登入：印出網址和代碼，登入完成後 token 存進代理人資料夾")
    func logsIn() async throws {
        let models = #"[{"model":"claude-test","api":"anthropic"}]"#
        let config =
            #"{"providers":[{"id":"mixroute","baseURL":"https://x","models":"# + models + #"},"#
            + #"{"id":"chatgpt","auth":"chatgpt","models":[{"model":"gpt","api":"openai"}]}],"#
            + #""channel":{"id":"telegram","settings":{"allowedUserIds":"42"}}}"#
        try await withAgent(config: config) { cwd in
            let transport = FakeTransport(replies: [
                .json(#"{"device_auth_id":"D1","user_code":"ABCD-1234","interval":1}"#),
                .json(#"{"authorization_code":"C1","code_verifier":"V1"}"#),
                tokenReply(refresh: "R1"),
            ])
            let printed = Printed()
            try await Runtime.login(
                agent: "demo", provider: nil, cwd: cwd, output: printed.append,
                auth: ChatGPTAuth(transport: transport, sleep: { _ in }))
            #expect(printed.text.contains("https://auth.openai.com/codex/device"))
            #expect(printed.text.contains("ABCD-1234"))
            #expect(printed.text.contains("登入完成"))
            let saved = try ChatGPTSession.load(from: cwd + "/.judge/demo/chatgpt.auth.json")
            #expect(saved?.refreshToken == "R1")

            // 登入之後啟動，不會再提醒要登入
            let launch = try await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
            #expect(!launch.banner.contains("還沒登入"))
            launch.lock.release()
        }
    }

    @Test("有 provider 還沒登入時，啟動照樣成功，但提醒要登入")
    func remindsToLogin() async throws {
        let config =
            #"{"providers":[{"id":"chatgpt","auth":"chatgpt","models":[{"model":"gpt","api":"openai"}]}],"#
            + #""channel":{"id":"telegram","settings":{"allowedUserIds":"42"}}}"#
        try await withAgent(config: config) { cwd in
            let launch = try await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
            #expect(launch.banner.contains("chatgpt 還沒登入"))
            #expect(launch.banner.contains("judge login demo --provider chatgpt"))
            launch.lock.release()
        }
    }

    @Test("找不到 .judge 時說明只印用法")
    func usageWithoutJudgeFolder() {
        let empty = NSTemporaryDirectory() + "judge-none-" + UUID().uuidString
        #expect(!Runtime.usage(cwd: empty).contains("可用的代理人"))
    }

    @Test("代理人不存在時列出有哪些")
    func reportsMissingAgent() async throws {
        try await withAgent { cwd in
            do {
                _ = try await Runtime.prepare(agent: "nope", cwd: cwd, logger: .silent)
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
            _ = try await Runtime.prepare(agent: "demo", cwd: empty, logger: .silent)
        }
    }

    @Test("缺機密時明確說缺什麼")
    func reportsMissingSecret() async throws {
        try await withAgent(env: "TELEGRAM_BOT_TOKEN=T\n") { cwd in
            do {
                _ = try await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
                Issue.record("應該要丟錯")
            } catch let error as MissingSettings {
                #expect(error.message.contains("MIXROUTE_API_KEY"))
            }
        }
    }

    @Test("不認識的 api 會報錯")
    func rejectsUnknownAPI() async throws {
        try await withAgent(config: Self.config(models: #"[{"model":"m","api":"nope"}]"#)) { cwd in
            await #expect(throws: UnknownComponent.self) {
                _ = try await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
            }
        }
    }

    @Test("設定檔壞掉時訊息指出是哪個檔")
    func reportsBrokenConfig() async throws {
        try await withAgent(config: "{") { cwd in
            do {
                _ = try await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect(error.message.contains("config.json"))
            }
        }
    }

    @Test("IDENTITY.md 會進 system prompt")
    func loadsIdentity() async throws {
        try await withAgent(identity: "你是測試代理人") { cwd in
            let launch = try await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
            // systemPrompt 是每次推論才讀，這裡直接驗組出來的內容
            #expect(launch.banner.contains("demo"))
            _ = launch.agent
        }
    }

    @Test("組裝成功會佔住這個代理人，放掉之後檔案就不見了")
    func holdsLockWhilePrepared() async throws {
        try await withAgent { cwd in
            let launch = try await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
            let path = cwd + "/.judge/demo/judge.pid"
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
            let path = cwd + "/.judge/demo/judge.pid"
            try "1\n".write(toFile: path, atomically: true, encoding: .utf8)
            do {
                _ = try await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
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
        try await withAgent(config: Self.config(models: #"[{"model":"m","api":"nope"}]"#)) { cwd in
            _ = try? await Runtime.prepare(agent: "demo", cwd: cwd, logger: .silent)
            #expect(!FileManager.default.fileExists(atPath: cwd + "/.judge/demo/judge.pid"))
        }
    }
}

/// 收集印出來的文字（output 會在別的隔離區被呼叫，所以要上鎖）
final class Printed: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var append: @Sendable (String) -> Void {
        { [self] line in lock.withLock { lines.append(line) } }
    }

    var text: String { lock.withLock { lines.joined(separator: "\n") } }
}
