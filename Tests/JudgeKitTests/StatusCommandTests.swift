import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

@Suite("/status")
struct StatusCommandTests {
    func makeAgent(model: FakeModel, channel: FakeChannel, store: SessionStore) -> Agent {
        Agent(model: model, channel: channel, store: store, logger: .silent) { "系統提示" }
    }

    func makeAgent(model: FakeModel, channel: FakeChannel) async throws -> Agent {
        makeAgent(model: model, channel: channel, store: try await SessionStore(path: ":memory:"))
    }

    @Test("/status 回報模型和訊息數")
    func statusCommand() async throws {
        let model = FakeModel(model: "m-1", replies: [.text("一")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "A"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "/status"))
        await agent.drain()
        #expect(await channel.sentTexts[1].contains("m-1"))
        #expect(await channel.sentTexts[1].contains("2 則"))
    }

    @Test("/status 在還沒開始時說明下一則會開新的一段")
    func statusBeforeFirstMessage() async throws {
        let channel = FakeChannel()
        let agent = try await makeAgent(model: FakeModel(replies: []), channel: channel)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "/status"))
        await agent.drain()
        #expect(await channel.sentTexts[0].contains("還沒開始"))
    }
}
