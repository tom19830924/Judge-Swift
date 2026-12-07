import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

@Suite("/new")
struct NewCommandTests {
    func makeAgent(model: FakeModel, channel: FakeChannel, store: SessionStore) -> Agent {
        Agent(model: model, channel: channel, store: store, logger: .silent) { "系統提示" }
    }

    func makeAgent(model: FakeModel, channel: FakeChannel) async throws -> Agent {
        makeAgent(model: model, channel: channel, store: try await SessionStore(path: ":memory:"))
    }

    func send(_ agent: Agent, _ text: String) async {
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: text))
        await agent.drain()
    }

    @Test("/new 之後開新的一段，不帶舊的上下文")
    func newCommandStartsFreshSession() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "A"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "/new"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "B"))
        await agent.drain()

        #expect(await model.requests.count == 2)
        #expect(await model.requests[1].messages == [.user("B")])
    }

    @Test("/new 之後的訊息開在新的一段，舊的還留著")
    func newCommandStartsAnotherSession() async throws {
        let clock = StepClock()
        let store = try await SessionStore(path: ":memory:", now: clock.read)
        let model = FakeModel(replies: [.text("一"), .text("二")])
        let agent = makeAgent(model: model, channel: FakeChannel(), store: store)
        await send(agent, "甲")
        await send(agent, "/new")
        clock.advance(60)
        await send(agent, "乙")

        let recent = try await store.recentSessions(chatID: "1", limit: 10)
        #expect(recent.map(\.title) == ["乙", "甲"])
        #expect(await model.requests[1].messages == [.user("乙")])
    }

    @Test("/new 之後沒傳訊息就不會留下空的對話")
    func newCommandLeavesNoEmptySession() async throws {
        let store = try await SessionStore(path: ":memory:")
        let agent = makeAgent(model: FakeModel(replies: []), channel: FakeChannel(), store: store)
        await send(agent, "/new")
        #expect(try await store.recentSessions(chatID: "1", limit: 10).isEmpty)
    }
}
