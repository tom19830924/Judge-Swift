import Foundation
import Testing

@testable import JudgeRuntime

@Suite("Assembly")
struct AssemblyTests {
    let config = Config(
        provider: .init(id: "mixroute", settings: ["model": "claude-test"]),
        channel: .init(id: "telegram", settings: ["allowedUserIds": "42, 43"]),
    )

    @Test("mixroute 需要 API key")
    func requiresApiKey() {
        #expect(throws: RuntimeError.self) {
            _ = try Assembly.makeModel(config: config, environment: [:])
        }
    }

    @Test("組出 mixroute 的模型用戶端")
    func makesModel() throws {
        let model = try Assembly.makeModel(config: config, environment: ["MIXROUTE_API_KEY": "K"])
        #expect(model.model == "claude-test")
    }

    @Test("不認識的服務商會報錯")
    func rejectsUnknownProvider() {
        var other = config
        other.provider.id = "nope"
        #expect(throws: RuntimeError.self) {
            _ = try Assembly.makeModel(config: other, environment: ["MIXROUTE_API_KEY": "K"])
        }
    }

    @Test("telegram 需要 bot token")
    func requiresToken() {
        #expect(throws: RuntimeError.self) {
            _ = try Assembly.makeChannel(config: config, environment: [:])
        }
    }

    @Test("白名單為空時報錯")
    func requiresAllowList() {
        var other = config
        other.channel.settings["allowedUserIds"] = " , "
        #expect(throws: RuntimeError.self) {
            _ = try Assembly.makeChannel(config: other, environment: ["TELEGRAM_BOT_TOKEN": "T"])
        }
    }

    @Test("組出 telegram 通訊軟體")
    func makesChannel() throws {
        _ = try Assembly.makeChannel(config: config, environment: ["TELEGRAM_BOT_TOKEN": "T"])
    }

    @Test("不認識的通訊軟體會報錯")
    func rejectsUnknownChannel() {
        var other = config
        other.channel.id = "nope"
        #expect(throws: RuntimeError.self) {
            _ = try Assembly.makeChannel(config: other, environment: ["TELEGRAM_BOT_TOKEN": "T"])
        }
    }

    @Test("顯示用的通訊軟體名稱")
    func channelDisplayName() {
        #expect(Assembly.channelName(id: "telegram") == "Telegram")
        #expect(Assembly.channelName(id: "custom") == "custom")
    }
}
