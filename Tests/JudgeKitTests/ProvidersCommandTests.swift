import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

@Suite("/providers")
struct ProvidersCommandTests {
    let claude = FakeModel(
        provider: "mixroute", model: "claude", replies: [.text("我是 Claude"), .text("又是 Claude")])
    let gpt = FakeModel(provider: "mixroute", model: "gpt", replies: [.text("我是 GPT")])
    let channel = FakeChannel()

    func makeAgent() async throws -> Agent {
        let catalog = ModelCatalog(options: [
            ModelOption(client: claude, api: "anthropic"), ModelOption(client: gpt, api: "openai"),
        ])
        return Agent(
            models: ModelSelection(catalog: catalog), channel: channel,
            store: try await SessionStore(path: ":memory:"), logger: .silent
        ) { "系統提示" }
    }

    func send(_ agent: Agent, _ text: String, chatID: String = "1") async {
        await agent.handleMessage(IncomingMessage.typed(chatID: chatID, text: text))
        await agent.drain()
    }

    @Test("/providers 列出所有模型，▶ 標目前用的，按下去送出編號")
    func listsModels() async throws {
        let agent = try await makeAgent()
        await send(agent, "/providers")
        let buttons = try #require(await channel.sentButtons.last)
        #expect(buttons.map(\.label) == ["▶ mixroute / claude", "mixroute / gpt"])
        #expect(buttons.map(\.payload) == ["/providers 1", "/providers 2"])
    }

    @Test("換了之後下一輪用新的模型，歷史整段帶過去，回覆標上新的來源")
    func switchesBetweenTurns() async throws {
        let agent = try await makeAgent()
        await send(agent, "甲")
        await send(agent, "/providers 2")
        await send(agent, "乙")

        #expect(await channel.sentTexts.contains("已換成：mixroute / gpt，下一輪開始生效。"))
        let request = try #require(await gpt.requests.first)
        #expect(request.messages.untagged == [.user("甲"), .assistant("我是 Claude"), .user("乙")])
        // 前一輪是 Claude 產生的，標記要留著，GPT 的轉接器才知道那則不是自己的
        #expect(request.messages[1].model == "claude")
        #expect(await claude.requests.count == 1)
    }

    @Test("模型跟著聊天室：開新對話也沿用，別的聊天室不受影響")
    func followsChatNotSession() async throws {
        let agent = try await makeAgent()
        await send(agent, "/providers 2")
        await send(agent, "/new")
        await send(agent, "乙")
        await send(agent, "丙", chatID: "2")
        #expect(await gpt.requests.count == 1)
        #expect(await claude.requests.count == 1)
    }

    @Test("/status 顯示這個聊天室目前的模型")
    func statusShowsCurrentModel() async throws {
        let agent = try await makeAgent()
        await send(agent, "/providers 2")
        await send(agent, "/status")
        #expect(await channel.sentTexts.last?.contains("mixroute / gpt") == true)
    }

    @Test("已經在用的、或不存在的編號講清楚")
    func reportsNoopAndBadNumbers() async throws {
        let agent = try await makeAgent()
        await send(agent, "/providers 1")
        #expect(await channel.sentTexts.last == "已經在用：mixroute / claude")
        await send(agent, "/providers 9")
        #expect(await channel.sentTexts.last?.contains("沒有編號 9") == true)
    }
}
