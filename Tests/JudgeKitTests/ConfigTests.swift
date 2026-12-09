import Foundation
import Testing

@testable import JudgeKit

@Suite("設定檔")
struct ConfigTests {
    func withTempDir(_ body: (String) throws -> Void) rethrows {
        let dir = NSTemporaryDirectory() + "judge-test-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try body(dir)
    }

    /// 最小的合法設定，測別的欄位時拿來改
    static let minimal = #"""
        {"providers":[{"id":"mixroute","baseURL":"https://x","model":"m","api":"anthropic"}],
        "channel":{"id":"telegram","settings":{}}}
        """#

    func load(_ json: String) throws -> Config {
        var result: Config?
        try withTempDir { dir in
            let path = dir + "/config.json"
            try json.write(toFile: path, atomically: true, encoding: .utf8)
            result = try Config.load(from: path)
        }
        return try #require(result)
    }

    /// 只換 providers 那一段的設定檔
    func config(providers: String) -> String {
        #"{"providers":"# + providers + #","channel":{"id":"telegram","settings":{}}}"#
    }

    /// 預期讀取會失敗，回傳錯誤訊息
    func loadError(_ json: String) -> String? {
        do {
            _ = try load(json)
            Issue.record("應該要丟錯：\(json)")
            return nil
        } catch let error as RuntimeError {
            return error.message
        } catch {
            Issue.record("錯誤型別不對：\(error)")
            return nil
        }
    }

    @Test("每個服務商一個模型：model、api 和服務商的欄位寫在同一層，其他欄位都是模型的參數")
    func loadsConfig() throws {
        let config = try load(
            #"""
            {"providers":[
              {"id":"mixroute","baseURL":"https://api.mixroute.ai","model":"gpt-6.1-sol","api":"openai","effort":"medium"},
              {"id":"linkai","baseURL":"https://linkai.llc","model":"claude-opus-5","api":"anthropic","thinking":false}],
            "channel":{"id":"telegram","settings":{"allowedUserIds":"1"}}}
            """#)
        #expect(config.providers.map(\.id) == ["mixroute", "linkai"])
        let mixroute = config.providers[0]
        #expect(mixroute.baseURL == "https://api.mixroute.ai")
        #expect(
            mixroute.model
                == Config.ModelEntry(model: "gpt-6.1-sol", api: "openai", options: ["effort": "medium"]))
        #expect(config.providers[1].model.options == ["thinking": false])
        #expect(config.channel.settings["allowedUserIds"] == "1")
    }

    @Test("寫出去再讀回來內容一樣，模型的欄位跟服務商寫在同一層")
    func roundTrip() throws {
        try withTempDir { dir in
            let path = dir + "/config.json"
            let config = Config(
                providers: [
                    .init(
                        id: "mixroute", baseURL: "https://x",
                        model: .init(model: "m", api: "anthropic", options: ["thinking": true]))
                ],
                channel: .init(id: "telegram", settings: ["allowedUserIds": "1"]))
            try config.save(to: path)
            #expect(try Config.load(from: path) == config)
            let text = try String(contentsOfFile: path, encoding: .utf8)
            #expect(text.contains(#""model" : "m""#))
            #expect(text.contains(#""thinking" : true"#))
            // 會有人打開來讀：網址的 / 不能寫成 \/
            #expect(text.contains(#""baseURL" : "https://x""#))
            #expect(!text.contains(#"\/"#))
        }
    }

    @Test("服務商少了 model 或 api 就報錯，訊息指出是哪個服務商")
    func requiresModelAndAPI() {
        for fields in [#""api":"anthropic""#, #""model":"m""#] {
            let message = loadError(config(providers: #"[{"id":"p","baseURL":"https://x","# + fields + "}]"))
            #expect(message?.contains("p ") == true || message?.contains("p 的") == true)
        }
    }

    @Test("providers 是空的、或 id 重複都報錯")
    func rejectsBadProviders() {
        let provider = #"{"id":"p","baseURL":"https://x","model":"m","api":"anthropic"}"#
        for providers in ["[]", "[\(provider),\(provider)]"] {
            #expect(loadError(config(providers: providers))?.contains("providers") == true)
        }
    }

    @Test("用 ChatGPT 登入的 provider 可以不寫 baseURL；用 key 的一定要寫；auth 只認得 chatgpt")
    func validatesAuth() throws {
        let chatGPT = try load(
            config(providers: #"[{"id":"chatgpt","auth":"chatgpt","model":"gpt","api":"openai"}]"#))
        #expect(chatGPT.providers[0].usesChatGPTLogin)
        #expect(chatGPT.providers[0].baseURL == nil)

        #expect(throws: RuntimeError.self) {
            try load(config(providers: #"[{"id":"p","model":"m","api":"anthropic"}]"#))
        }
        #expect(throws: RuntimeError.self) {
            try load(config(providers: #"[{"id":"p","auth":"oauth","model":"m","api":"openai"}]"#))
        }
    }

    @Test("沒寫 maxSteps 就用預設值")
    func defaultsMaxSteps() throws {
        try withTempDir { dir in
            let path = dir + "/config.json"
            try Self.minimal
                .write(toFile: path, atomically: true, encoding: .utf8)
            let config = try Config.load(from: path)
            #expect(config.maxSteps == nil)
            #expect(config.steps == Config.defaultMaxSteps)
        }
    }

    @Test("寫了 maxSteps 就用設定的值")
    func readsMaxSteps() throws {
        try withTempDir { dir in
            let path = dir + "/config.json"
            try Self.minimal.replacingOccurrences(of: #""channel""#, with: #""maxSteps":80,"channel""#)
                .write(toFile: path, atomically: true, encoding: .utf8)
            #expect(try Config.load(from: path).steps == 80)
        }
    }

    @Test("maxSteps 不是正整數就報錯，不要默默用預設值")
    func rejectsBadMaxSteps() throws {
        try withTempDir { dir in
            let path = dir + "/config.json"
            try Self.minimal.replacingOccurrences(of: #""channel""#, with: #""maxSteps":0,"channel""#)
                .write(toFile: path, atomically: true, encoding: .utf8)
            do {
                _ = try Config.load(from: path)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect("\(error)".contains("maxSteps"))
            }
        }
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
}
