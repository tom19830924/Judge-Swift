import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

/// 指令一律透過 Agent 送進來測，確認指令不會被當成一般訊息交給模型。
@Suite("指令的分派")
struct CommandRouterTests {
    func makeAgent(model: FakeModel, channel: FakeChannel, store: SessionStore) -> Agent {
        Agent(model: model, channel: channel, store: store, logger: .silent) { "系統提示" }
    }

    func makeAgent(model: FakeModel, channel: FakeChannel) async throws -> Agent {
        makeAgent(model: model, channel: channel, store: try await SessionStore(path: ":memory:"))
    }

    @Test("不認識的指令會講出來，不會送去問模型")
    func unknownCommand() async throws {
        let model = FakeModel(replies: [])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "/nope"))
        await agent.drain()
        #expect(await model.requests.isEmpty)
        #expect(await channel.sentTexts[0].contains("/nope"))
    }

    @Test("指令名大小寫敏感，/New 不等於 /new")
    func commandsAreCaseSensitive() async throws {
        let channel = FakeChannel()
        let agent = try await makeAgent(model: FakeModel(replies: []), channel: channel)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "/New"))
        await agent.drain()
        #expect(await channel.sentTexts == ["不認識的指令：/New"])
    }

    @Test("指令選單列出的每個指令都真的能用") func everyAdvertisedCommandWorks() async throws {
        // 選單是整份覆蓋送給通訊軟體的，列了做不到的指令等於騙用戶。
        // 選單和分派現在出自同一份清單，這個測試確保每個指令至少都有回應
        for command in Agent.commands {
            let channel = FakeChannel()
            let agent = try await makeAgent(model: FakeModel(replies: []), channel: channel)
            await agent.handleMessage(
                IncomingMessage.typed(chatID: "1", text: command.slashed))
            await agent.drain()
            let replies = await channel.sentTexts
            #expect(replies.count == 1, "\(command.slashed) 沒有回應")
            #expect(replies.first?.contains("不認識的指令") == false, "\(command.slashed) 不被支援")
        }
    }
}
