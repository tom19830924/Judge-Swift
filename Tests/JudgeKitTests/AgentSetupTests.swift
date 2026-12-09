import Foundation
import HTTPKit
import Testing

@testable import JudgeKit

@Suite("在終端機建立代理人")
struct AgentSetupTests {
    struct Failed: Error {}

    /// 假的終端機：依序回答，token 檢查照 `validTokens` 判斷
    final class Script: @unchecked Sendable {
        var answers: [String]
        var secrets: [String]
        var printed: [String] = []

        init(secrets: [String], answers: [String]) {
            self.secrets = secrets
            self.answers = answers
        }

        func setup(validTokens: Set<String> = ["123:good"]) -> AgentSetup {
            AgentSetup(
                input: { self.answers.isEmpty ? nil : self.answers.removeFirst() },
                secretInput: { _ in self.secrets.isEmpty ? nil : self.secrets.removeFirst() },
                output: { self.printed.append($0) },
                verifyToken: { token in
                    guard validTokens.contains(token) else { throw Failed() }
                    return "judge_bot"
                })
        }
    }

    func withTempDir(_ body: (String) async throws -> Void) async rethrows {
        let dir = NSTemporaryDirectory() + "judge-setup-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try await body(dir)
    }

    @Test("問完 token 和名稱，建好資料夾、.env 和 config.json")
    func createsAgent() async throws {
        try await withTempDir { cwd in
            let script = Script(secrets: ["123:good"], answers: ["judge", "42"])
            let name = try await script.setup().run(cwd: cwd)
            #expect(name == "judge")

            let dir = cwd + "/.judge/judge"
            let env = try String(contentsOfFile: dir + "/.env", encoding: .utf8)
            #expect(env == "TELEGRAM_BOT_TOKEN=123:good\n")
            let data = try Data(contentsOf: URL(fileURLWithPath: dir + "/config.json"))
            let config = try JSONDecoder().decode(Config.self, from: data)
            #expect(config.providers.isEmpty)
            #expect(config.channel.id == "telegram")
            #expect(config.channel.settings["allowedUserIds"] == "42")
            #expect(AgentSetup.needsSetup(try AgentPaths(home: cwd + "/.judge", name: "judge")))
            #expect(script.printed.contains("已連上 @judge_bot\n"))

            // 裡面有 token：資料夾和 .env 只有自己讀得到
            let files = FileManager.default
            #expect(try files.attributesOfItem(atPath: dir)[.posixPermissions] as? Int == 0o700)
            #expect(try files.attributesOfItem(atPath: dir + "/.env")[.posixPermissions] as? Int == 0o600)
            #expect(AgentPaths.listAgents(home: cwd + "/.judge") == ["judge"])
        }
    }

    @Test("token 不能用、或是空的就再問一次")
    func retriesBadToken() async throws {
        try await withTempDir { cwd in
            let script = Script(secrets: ["", "bad", "123:good"], answers: ["judge", "42"])
            _ = try await script.setup().run(cwd: cwd)
            #expect(script.printed.filter { $0.contains("這個 token 不能用") }.count == 1)
        }
    }

    @Test("Telegram 不認得 token 時講白話，其他錯誤照原文")
    func explainsTokenProblem() {
        let unknown = AgentSetup.tokenProblem(HTTPError.status(code: 401, body: "{}"))
        #expect(unknown.contains("Telegram 不認得這個 token"))
        let offline = AgentSetup.tokenProblem(HTTPError.transport(message: "斷線"))
        #expect(offline.contains("連線失敗：斷線"))
    }

    @Test("名稱不合規則、或已經有了就再問一次")
    func retriesBadName() async throws {
        try await withTempDir { cwd in
            try FileManager.default.createDirectory(
                atPath: cwd + "/.judge/taken", withIntermediateDirectories: true)
            try "{}".write(toFile: cwd + "/.judge/taken/config.json", atomically: true, encoding: .utf8)
            let script = Script(secrets: ["123:good"], answers: ["中文", "-x", "taken", "ok_1", "42"])
            let name = try await script.setup().run(cwd: cwd)
            #expect(name == "ok_1")
            #expect(script.printed.filter { $0.contains("名稱只能用") }.count == 2)
            #expect(script.printed.contains { $0.contains("「taken」已經有了") })
        }
    }

    @Test("名稱是個空資料夾（沒有 config.json）時可以直接用，設定檔寫進去")
    func reusesEmptyFolder() async throws {
        try await withTempDir { cwd in
            try FileManager.default.createDirectory(
                atPath: cwd + "/.judge/judge", withIntermediateDirectories: true)
            let script = Script(secrets: ["123:good"], answers: ["judge", "42"])
            #expect(try await script.setup().run(cwd: cwd) == "judge")
            #expect(FileManager.default.fileExists(atPath: cwd + "/.judge/judge/config.json"))
        }
    }

    @Test("帳號編號不是數字就再問一次")
    func retriesBadOwner() async throws {
        try await withTempDir { cwd in
            let script = Script(
                secrets: ["123:good"], answers: ["judge", "", "@me", "-5", "１２３", "42"])
            _ = try await script.setup().run(cwd: cwd)
            #expect(script.printed.filter { $0.contains("帳號編號是一串數字") }.count == 4)
        }
    }

    @Test("有模型、或設定檔讀不到時不算「還沒設定」")
    func needsSetupOnlyWithoutModels() async throws {
        try await withTempDir { cwd in
            let paths = try AgentPaths(home: cwd + "/.judge", name: "demo")
            #expect(!AgentSetup.needsSetup(paths))
            try FileManager.default.createDirectory(atPath: paths.dir, withIntermediateDirectories: true)
            let provider = #"{"id":"m","baseURL":"https://x","model":"c","api":"anthropic"}"#
            let config = #"{"providers":["# + provider + #"],"channel":{"id":"telegram"}}"#
            try config.write(toFile: paths.config, atomically: true, encoding: .utf8)
            #expect(!AgentSetup.needsSetup(paths))
        }
    }

    @Test("輸入結束（沒有人可以回答）時報錯，什麼都不建")
    func stopsWhenInputEnds() async throws {
        try await withTempDir { cwd in
            let script = Script(secrets: ["123:good"], answers: [])
            await #expect(throws: RuntimeError.self) { try await script.setup().run(cwd: cwd) }
            #expect(!FileManager.default.fileExists(atPath: cwd + "/.judge"))
        }
    }

    /// 把一串按鍵餵進去，回傳畫出來的東西和最後的結果
    func type(_ keys: [UInt8]) -> (echo: String, result: AgentSetup.MaskedLine.Action?) {
        var line = AgentSetup.MaskedLine()
        var echo = ""
        for key in keys {
            switch line.feed(key) {
            case .echo(let text): echo += text
            case let action?: return (echo, action)
            case nil: break
            }
        }
        return (echo, nil)
    }

    @Test("token 每打一個字畫一個 *，Enter 完成")
    func masksInput() {
        let typed = type(Array("12:ab".utf8) + [0x0D])
        #expect(typed.echo == "*****")
        #expect(typed.result == .done("12:ab"))
    }

    @Test("退格刪掉最後一個字，中文整個字刪掉；方向鍵不算輸入")
    func editsInput() {
        let erase = "\u{8} \u{8}"
        let left: [UInt8] = [0x1B, 0x5B, 0x44]
        let keys = Array("ab".utf8) + [0x7F] + Array("中".utf8) + [0x7F] + left + Array("c".utf8) + [0x0D]
        let typed = type(keys)
        #expect(typed.echo == "**" + erase + "*" + erase + "*")
        #expect(typed.result == .done("ac"))
    }

    @Test("Ctrl+C 是取消；一個字都沒打就按 Ctrl+D 是輸入結束")
    func cancelsInput() {
        #expect(type(Array("ab".utf8) + [0x03]).result == .cancelled)
        #expect(type([0x04]).result == .ended)
        #expect(type(Array("a".utf8) + [0x04]).result == nil)
    }

    @Test("名稱規則：英文字母、數字、- 和 _，第一個字是英文字母或數字")
    func nameRules() {
        for name in ["judge", "judge-dev", "a_1", "J2"] { #expect(AgentSetup.isValidName(name)) }
        for name in ["", "-x", "_x", ".x", "a b", "中文", "a/b", String(repeating: "a", count: 65)] {
            #expect(!AgentSetup.isValidName(name))
        }
    }
}
