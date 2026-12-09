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
        {"providers":[{"id":"mixroute","baseURL":"https://x","models":[{"model":"m","api":"anthropic"}]}],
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

    @Test("讀得出 providers、模型和 channel 設定，模型的其他欄位都是參數")
    func loadsConfig() throws {
        let config = try load(
            #"""
            {"providers":[{"id":"mixroute","baseURL":"https://api.mixroute.ai","models":[
              {"model":"claude-opus-5","api":"anthropic","thinking":true,"effort":"high"},
              {"model":"gpt-6.1-sol","api":"openai"}]}],
            "channel":{"id":"telegram","settings":{"allowedUserIds":"1"}}}
            """#)
        let provider = try #require(config.providers.first)
        #expect(provider.id == "mixroute")
        #expect(provider.baseURL == "https://api.mixroute.ai")
        #expect(provider.models.map(\.model) == ["claude-opus-5", "gpt-6.1-sol"])
        #expect(provider.models[0].api == "anthropic")
        #expect(provider.models[0].options == ["thinking": true, "effort": "high"])
        #expect(provider.models[1].options.isEmpty)
        #expect(config.channel.settings["allowedUserIds"] == "1")
    }

    @Test("寫出去再讀回來內容一樣")
    func roundTrip() throws {
        try withTempDir { dir in
            let path = dir + "/config.json"
            let config = Config(
                providers: [
                    .init(
                        id: "mixroute", baseURL: "https://x",
                        models: [.init(model: "m", api: "anthropic", options: ["thinking": true])])
                ],
                channel: .init(id: "telegram", settings: ["allowedUserIds": "1"]))
            try config.save(to: path)
            #expect(try Config.load(from: path) == config)
            // 會有人打開來讀：網址的 / 不能寫成 \/
            let text = try String(contentsOfFile: path, encoding: .utf8)
            #expect(text.contains(#""baseURL" : "https://x""#))
            #expect(!text.contains(#"\/"#))
        }
    }

    @Test("模型少了 model 或 api 就報錯")
    func requiresModelAndAPI() {
        for broken in [#"{"api":"anthropic"}"#, #"{"model":"m"}"#] {
            let json =
                #"{"providers":[{"id":"p","baseURL":"https://x","models":["# + broken
                + #"]}],"channel":{"id":"telegram","settings":{}}}"#
            #expect(throws: RuntimeError.self) { try load(json) }
        }
    }

    @Test("providers 是空的、id 重複、或 provider 沒有模型都報錯")
    func rejectsBadProviders() {
        let model = #"{"model":"m","api":"anthropic"}"#
        let cases = [
            #"[]"#,
            #"[{"id":"p","baseURL":"https://x","models":[\#(model)]},{"id":"p","baseURL":"https://y","models":[\#(model)]}]"#,
            #"[{"id":"p","baseURL":"https://x","models":[]}]"#,
        ]
        for providers in cases {
            let json = #"{"providers":"# + providers + #","channel":{"id":"telegram","settings":{}}}"#
            do {
                _ = try load(json)
                Issue.record("應該要丟錯：\(providers)")
            } catch let error as RuntimeError {
                #expect(error.message.contains("providers"))
            } catch {
                Issue.record("錯誤型別不對：\(error)")
            }
        }
    }

    @Test("用 ChatGPT 登入的 provider 可以不寫 baseURL；用 key 的一定要寫；auth 只認得 chatgpt")
    func validatesAuth() throws {
        let chatGPT = try load(
            #"""
            {"providers":[{"id":"chatgpt","auth":"chatgpt","models":[{"model":"gpt","api":"openai"}]}],
            "channel":{"id":"telegram","settings":{}}}
            """#)
        #expect(chatGPT.providers[0].usesChatGPTLogin)
        #expect(chatGPT.providers[0].baseURL == nil)

        let noURL =
            #"{"providers":[{"id":"p","models":[{"model":"m","api":"anthropic"}]}],"channel":{"id":"telegram","settings":{}}}"#
        #expect(throws: RuntimeError.self) { try load(noURL) }
        let badAuth =
            #"{"providers":[{"id":"p","auth":"oauth","models":[{"model":"m","api":"openai"}]}],"channel":{"id":"telegram","settings":{}}}"#
        #expect(throws: RuntimeError.self) { try load(badAuth) }
    }

    @Test("舊格式的設定檔直接講怎麼改")
    func explainsOldFormat() {
        let json =
            #"{"provider":{"id":"mixroute","settings":{"model":"m"}},"channel":{"id":"telegram","settings":{}}}"#
        do {
            _ = try load(json)
            Issue.record("應該要丟錯")
        } catch let error as RuntimeError {
            #expect(error.message.contains("舊格式"))
            #expect(error.message.contains("providers"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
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
