import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

@Suite("模型清單")
struct ModelCatalogTests {
    func provider(
        _ id: String = "mixroute", model: Config.ModelEntry = .init(model: "claude-a", api: "anthropic"),
    ) -> Config.Provider {
        Config.Provider(id: id, baseURL: "https://x", model: model)
    }

    @Test("照設定檔建出每個服務商，一家一個，第一個是第一次用的")
    func buildsInOrder() throws {
        let catalog = try ModelCatalog.build(
            providers: [
                provider(model: .init(model: "gpt-a", api: "openai")),
                provider("linkai", model: .init(model: "claude-c", api: "anthropic")),
            ],
            secrets: ["MIXROUTE_API_KEY": "K1", "LINKAI_API_KEY": "K2"])
        #expect(catalog.options.map(\.label) == ["mixroute / gpt-a", "linkai / claude-c"])
        #expect(catalog.defaultOption.label == "mixroute / gpt-a")
        #expect(catalog.secretKeys == ["MIXROUTE_API_KEY", "LINKAI_API_KEY"])
    }

    /// 兩家服務商的選擇，對話紀錄裡的回覆用 `reply(from:)` 造
    func selection() throws -> ModelSelection {
        ModelSelection(
            catalog: try ModelCatalog.build(
                providers: [provider(), provider("linkai")],
                secrets: ["MIXROUTE_API_KEY": "K", "LINKAI_API_KEY": "K"]))
    }

    func reply(from provider: String) -> Message {
        Message(role: .assistant, content: [.text("好")], provider: provider, model: "m")
    }

    @Test("跟著對話紀錄：用最後一則模型回覆的服務商，用戶訊息不算")
    func followsLastReply() async throws {
        let models = try selection()
        await models.follow([reply(from: "mixroute"), reply(from: "linkai"), .user("再來")], chatID: "1")
        #expect(await models.current(chatID: "1").provider == "linkai")
        // 別的聊天室不受影響
        #expect(await models.current(chatID: "2").provider == "mixroute")
    }

    @Test("換掉某家的用戶端：正在用這家的聊天室接著就用新的模型，別家不受影響")
    func replacesOption() async throws {
        let models = try selection()
        await models.select(1, chatID: "1")
        await models.replace(
            ModelOption(client: FakeModel(provider: "linkai", model: "new", replies: []), api: "anthropic"))
        #expect(await models.current(chatID: "1").label == "linkai / new")
        #expect(await models.current(chatID: "2").label == "mixroute / claude-a")
        // 清單裡沒有的服務商不會被加進來
        await models.replace(ModelOption(client: FakeModel(provider: "nope", replies: []), api: "openai"))
        #expect(await models.catalog.options.count == 2)
    }

    @Test("還沒有回覆、或那家服務商已經不在設定檔裡，就用第一個")
    func followsFallsBackToFirst() async throws {
        let models = try selection()
        await models.select(1, chatID: "1")
        await models.follow([.user("嗨")], chatID: "1")
        #expect(await models.current(chatID: "1").provider == "mixroute")
        await models.select(1, chatID: "1")
        await models.follow([reply(from: "removed")], chatID: "1")
        #expect(await models.current(chatID: "1").provider == "mixroute")
    }

    @Test("key 的名稱是 id 轉大寫加 _API_KEY，非英數換成底線")
    func keyNames() {
        #expect(ModelCatalog.keyName(for: "mixroute") == "MIXROUTE_API_KEY")
        #expect(ModelCatalog.keyName(for: "my-gateway.2") == "MY_GATEWAY_2_API_KEY")
    }

    @Test("少了 key 就報錯，講出要在 .env 寫哪個名稱")
    func requiresKey() {
        do {
            _ = try ModelCatalog.build(providers: [provider()], secrets: [:])
            Issue.record("應該要丟錯")
        } catch let error as MissingSettings {
            #expect(error.message.contains("MIXROUTE_API_KEY"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }

    @Test("模型參數打錯字時啟動就報錯，不用等切過去才失敗")
    func rejectsUnknownOptions() {
        let entry = Config.ModelEntry(model: "claude-a", api: "anthropic", options: ["thinkng": true])
        #expect(throws: UnknownSettings.self) {
            _ = try ModelCatalog.build(
                providers: [provider(model: entry)], secrets: ["MIXROUTE_API_KEY": "K"])
        }
    }

    @Test("用 ChatGPT 登入的 provider 不用 key，網址用內建的；還沒登入時記下來，不擋啟動")
    func buildsChatGPTProvider() throws {
        let directory = NSTemporaryDirectory()
        let catalog = try ModelCatalog.build(
            providers: [
                Config.Provider(
                    id: "chatgpt-test", auth: "chatgpt", model: .init(model: "gpt", api: "openai"))
            ],
            secrets: [:], authDirectory: directory)
        let client = try #require(catalog.defaultOption.client as? OpenAIModel)
        #expect(client.provider == "chatgpt-test")
        #expect(client.client.baseURL == "https://chatgpt.com/backend-api")
        #expect(catalog.secretKeys.isEmpty)
        #expect(catalog.loginRequired == ["chatgpt-test"])
        #expect(ModelCatalog.tokenPath(for: "chatgpt-test", in: "/a") == "/a/chatgpt-test.auth.json")
    }

    @Test("ChatGPT 登入只能配 api 是 openai 的模型")
    func chatGPTOnlyForOpenAI() {
        #expect(throws: InvalidSetting.self) {
            _ = try ModelCatalog.build(
                providers: [
                    Config.Provider(
                        id: "chatgpt", auth: "chatgpt", model: .init(model: "c", api: "anthropic"))
                ],
                secrets: [:], authDirectory: NSTemporaryDirectory())
        }
    }

    @Test("模型參數會傳到用戶端")
    func passesOptions() throws {
        let entry = Config.ModelEntry(model: "claude-a", api: "anthropic", options: ["thinking": true])
        let catalog = try ModelCatalog.build(
            providers: [provider(model: entry)], secrets: ["MIXROUTE_API_KEY": "K"])
        let client = try #require(catalog.defaultOption.client as? AnthropicModel)
        #expect(client.thinking == true)
    }
}

@Suite("每個聊天室的模型")
struct ModelSelectionTests {
    let selection = ModelSelection(
        catalog: ModelCatalog(options: [
            ModelOption(client: FakeModel(provider: "p", model: "a", replies: []), api: "anthropic"),
            ModelOption(client: FakeModel(provider: "p", model: "b", replies: []), api: "anthropic"),
        ]))

    @Test("沒換過的聊天室用預設，換了只影響那個聊天室")
    func choosesPerChat() async {
        #expect(await selection.current(chatID: "1").model == "a")
        #expect(await selection.select(1, chatID: "1"))
        #expect(await selection.current(chatID: "1").model == "b")
        #expect(await selection.current(chatID: "2").model == "a")
    }

    @Test("清單外的位置不會被選上")
    func rejectsOutOfRange() async {
        #expect(await !selection.select(5, chatID: "1"))
        #expect(await selection.index(chatID: "1") == 0)
    }
}
