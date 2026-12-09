import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

@Suite("/models")
struct ModelsCommandTests {
    // MARK: - 選單的流程

    func flow(_ models: [String] = ["claude-opus-5", "gemini-4", "gpt-6"]) -> ModelsFlow {
        ModelsFlow(provider: "mixroute", models: models, current: "gpt-6")
    }

    @Test("Claude：選模型 → 推理開關 → 力度，寫成模型的參數")
    func anthropicPath() {
        var flow = flow()
        #expect(flow.rows.map { $0.map(\.label) } == [["claude-opus-5"], ["gemini-4"], ["▶ gpt-6"]])
        #expect(flow.handle("models:c0") == .render)
        #expect(flow.text.contains("推理要開嗎"))
        #expect(
            flow.rows == [
                [
                    MenuButton(label: "開", data: "models:think:on"),
                    MenuButton(label: "關", data: "models:think:off"),
                    MenuButton(label: "預設", data: "models:think:default"),
                ]
            ])
        #expect(flow.handle("models:think:on") == .render)
        #expect(flow.rows.flatMap { $0.map(\.label) } == ["low", "medium", "high", "xhigh", "max", "預設"])
        let entry = Config.ModelEntry(
            model: "claude-opus-5", api: "anthropic", options: ["thinking": true, "effort": "high"])
        #expect(flow.handle("models:effort:high") == .finish(entry))
        #expect(ModelsFlow.describe(entry) == "推理：開，力度：high")
    }

    @Test("GPT、Gemini 只問力度；選「預設」就不寫進設定")
    func effortOnly() {
        var flow = flow()
        #expect(flow.handle("models:c2") == .render)
        #expect(flow.text.contains("推理力度"))
        #expect(flow.rows.first?.first?.label == "none")
        let entry = Config.ModelEntry(model: "gpt-6", api: "openai")
        #expect(flow.handle("models:effort:default") == .finish(entry))
        #expect(ModelsFlow.describe(entry) == "力度：預設")
    }

    @Test("名稱看不出 API 的模型先問 API；不是這一步的按鈕不理")
    func asksAPI() {
        var flow = flow(["mystery"])
        #expect(flow.handle("models:effort:high") == nil)
        #expect(flow.handle("models:c0") == .render)
        #expect(flow.text.contains("「mystery」從名稱看不出"))
        #expect(flow.handle("models:think:on") == nil)
        #expect(flow.handle("models:api:gemini") == .render)
        #expect(flow.rows.flatMap { $0.map(\.label) } == ["minimal", "low", "medium", "high", "預設"])
    }

    @Test("模型多就分頁，換頁也是改寫同一則")
    func pages() {
        var flow = flow((1...10).map { "gpt-\($0)" })
        #expect(flow.text.contains("第 1/2 頁"))
        #expect(flow.handle("models:p1") == .render)
        #expect(flow.text.contains("第 2/2 頁"))
    }

    // MARK: - 實際跑一次

    /// 兩家服務商的設定檔，mixroute 現在用 gpt-6
    static let config = #"""
        {"providers":[
          {"id":"mixroute","baseURL":"https://x","model":"gpt-6","api":"openai"},
          {"id":"linkai","baseURL":"https://y","model":"claude-a","api":"anthropic","thinking":false}],
        "channel":{"id":"telegram","settings":{"allowedUserIds":"42"}}}
        """#

    func withAgent(_ body: (Agent, FakeChannel, String) async throws -> Void) async throws {
        let dir = NSTemporaryDirectory() + "judge-models-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/config.json"
        try Self.config.write(toFile: path, atomically: true, encoding: .utf8)
        let secrets = ["MIXROUTE_API_KEY": "K", "LINKAI_API_KEY": "K"]
        let catalog = try ModelCatalog.build(
            providers: try Config.load(from: path).providers, secrets: secrets)
        let settings = AgentSettings(
            configPath: path, secrets: secrets, authDirectory: dir, loginCommand: { $0 },
            fetchModels: { _, _ in ["gpt-6", "claude-opus-5"] })
        let channel = FakeChannel()
        let agent = Agent(
            models: ModelSelection(catalog: catalog), channel: channel,
            store: try await SessionStore(path: ":memory:"), logger: .silent, settings: settings
        ) { "系統提示" }
        try await body(agent, channel, path)
    }

    func send(_ agent: Agent, _ text: String) async {
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: text))
        await agent.drain()
    }

    func press(_ agent: Agent, _ data: String, on menu: String = "menu-0") async {
        await agent.handleMessage(
            IncomingMessage(chatID: "1", userID: "42", text: "", menu: MenuPress(messageID: menu, data: data))
        )
        await agent.drain()
    }

    @Test("/models 列出現在這家的模型，選完存進 config.json，馬上換掉用戶端")
    func switchesModel() async throws {
        try await withAgent { agent, channel, path in
            await send(agent, "/models")
            let menu = try #require(await channel.menus.first)
            #expect(menu.first?.text.contains("正在取得 mixroute") == true)
            #expect(menu.last?.rows.map { $0.map(\.label) } == [["claude-opus-5"], ["▶ gpt-6"]])

            await press(agent, "models:c0")
            await press(agent, "models:think:default")
            await press(agent, "models:effort:max")

            let last = try #require(await channel.menus.first?.last)
            #expect(last.text.contains("已換成：mixroute / claude-opus-5（推理：預設，力度：max）"))
            #expect(last.rows.isEmpty)
            // 設定檔換掉了 mixroute 的模型，linkai 不受影響
            let saved = try Config.load(from: path)
            #expect(
                saved.providers[0].model
                    == Config.ModelEntry(model: "claude-opus-5", api: "anthropic", options: ["effort": "max"])
            )
            #expect(saved.providers[1].model.model == "claude-a")
            #expect(await agent.models.current(chatID: "1").label == "mixroute / claude-opus-5")
        }
    }

    @Test("換了服務商之後，/models 列的是那一家；舊選單的按鈕不理")
    func followsCurrentProvider() async throws {
        try await withAgent { agent, channel, path in
            await send(agent, "/models")
            await send(agent, "/providers 2")
            await send(agent, "/models")
            #expect(await channel.menus.count == 2)
            #expect(await channel.menus[1].first?.text.contains("linkai") == true)

            await press(agent, "models:c1", on: "menu-0")
            #expect(await channel.menus[0].count == 2, "舊選單不該再被改寫")
            let saved = try Config.load(from: path)
            #expect(saved.providers[1].model.model == "claude-a")
        }
    }
}
