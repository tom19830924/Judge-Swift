import Foundation
import JudgeCore
import JudgeTestSupport
import Testing

@testable import JudgeRuntime

@Suite("Agent")
struct AgentTests {
    func makeAgent(model: FakeModel, channel: FakeChannel, maxHistory: Int = 100) -> Agent {
        // 測試不印 log，免得蓋掉測試結果
        Agent(model: model, channel: channel, maxHistory: maxHistory, logger: .silent) { "系統提示" }
    }

    @Test("收到訊息會問模型並把回覆送回同一個聊天室")
    func repliesToMessage() async throws {
        let model = FakeModel(reply: "你好")
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "嗨"))
        await agent.drain()

        #expect(await channel.sent.map(\.chatId) == ["1"])
        #expect(await channel.sentTexts == ["你好"])
        let request = await model.requests[0]
        #expect(request.system == "系統提示")
        #expect(request.messages == [.user("嗨")])
    }

    @Test("第二則訊息會帶上先前的對話")
    func keepsHistory() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "A"))
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "B"))
        await agent.drain()

        let second = await model.requests[1]
        #expect(second.messages == [.user("A"), .assistant("一"), .user("B")])
    }

    @Test("不同聊天室的歷史互不干擾")
    func separatesChats() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "A"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage(chatId: "2", userId: "42", text: "B"))
        await agent.drain()

        #expect(await model.requests[1].messages == [.user("B")])
    }

    @Test("超過上限的歷史會丟掉最舊的")
    func trimsHistory() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二"), .text("三")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, maxHistory: 2)
        for text in ["A", "B", "C"] {
            await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: text))
            await agent.drain()
        }
        // 存回去時留最後 2 則（上一輪的問答），加上這次的新訊息共 3 則
        #expect(await model.requests[2].messages == [.user("B"), .assistant("二"), .user("C")])
    }

    @Test("模型出錯時告訴用戶，而且不污染歷史")
    func reportsModelError() async throws {
        let model = FakeModel(replies: [.failure(RuntimeError.message("炸了")), .text("好")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "A"))
        await agent.drain()
        #expect(await channel.sentTexts[0].contains("炸了"))

        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "B"))
        await agent.drain()
        #expect(await model.requests[1].messages == [.user("B")])
    }

    @Test("模型回空字串時說明原因，不送空訊息")
    func handlesEmptyReply() async throws {
        let model = FakeModel(replies: [
            .response(ModelResponse(text: "  ", stopReason: .maxTokens, rawStopReason: "max_tokens"))
        ])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "A"))
        await agent.drain()
        #expect(await channel.sentTexts[0].contains("max_tokens"))
    }

    @Test("/new 清掉這個聊天室的歷史")
    func newCommandClearsHistory() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "A"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "/new"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "B"))
        await agent.drain()

        #expect(await model.requests.count == 2)
        #expect(await model.requests[1].messages == [.user("B")])
    }

    @Test("/status 回報模型和訊息數")
    func statusCommand() async throws {
        let model = FakeModel(model: "m-1", replies: [.text("一")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "A"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "/status"))
        await agent.drain()
        #expect(await channel.sentTexts[1].contains("m-1"))
        #expect(await channel.sentTexts[1].contains("2 則"))
    }

    @Test("不認識的指令會講出來，不會送去問模型")
    func unknownCommand() async throws {
        let model = FakeModel(replies: [])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: "/nope"))
        await agent.drain()
        #expect(await model.requests.isEmpty)
        #expect(await channel.sentTexts[0].contains("/nope"))
    }

    @Test("同一個聊天室的訊息依序處理")
    func processesInOrder() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二"), .text("三")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        for text in ["A", "B", "C"] {
            await agent.handleMessage(IncomingMessage(chatId: "1", userId: "42", text: text))
        }
        await agent.drain()
        #expect(await channel.sentTexts == ["一", "二", "三"])
    }
}
