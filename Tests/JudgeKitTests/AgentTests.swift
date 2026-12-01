import Foundation
import JudgeKit
import TestSupport
import Testing

@testable import JudgeKit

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
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "嗨"))
        await agent.drain()

        #expect(await channel.sent.map(\.chatID) == ["1"])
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
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "A"))
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "B"))
        await agent.drain()

        let second = await model.requests[1]
        #expect(second.messages == [.user("A"), .assistant("一"), .user("B")])
    }

    @Test("不同聊天室的歷史互不干擾")
    func separatesChats() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "A"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage(chatID: "2", userID: "42", text: "B"))
        await agent.drain()

        #expect(await model.requests[1].messages == [.user("B")])
    }

    @Test("超過上限的歷史會丟掉最舊的")
    func trimsHistory() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二"), .text("三")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, maxHistory: 2)
        for text in ["A", "B", "C"] {
            await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: text))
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
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "A"))
        await agent.drain()
        #expect(await channel.sentTexts[0].contains("炸了"))

        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "B"))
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
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "A"))
        await agent.drain()
        #expect(await channel.sentTexts[0].contains("max_tokens"))
    }

    @Test("/new 清掉這個聊天室的歷史")
    func newCommandClearsHistory() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "A"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "/new"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "B"))
        await agent.drain()

        #expect(await model.requests.count == 2)
        #expect(await model.requests[1].messages == [.user("B")])
    }

    @Test("/status 回報模型和訊息數")
    func statusCommand() async throws {
        let model = FakeModel(model: "m-1", replies: [.text("一")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "A"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "/status"))
        await agent.drain()
        #expect(await channel.sentTexts[1].contains("m-1"))
        #expect(await channel.sentTexts[1].contains("2 則"))
    }

    @Test("不認識的指令會講出來，不會送去問模型")
    func unknownCommand() async throws {
        let model = FakeModel(replies: [])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: "/nope"))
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
            await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: text))
        }
        await agent.drain()
        #expect(await channel.sentTexts == ["一", "二", "三"])
    }
}

@Suite("Agent 的工具迴圈")
struct AgentToolLoopTests {
    func makeAgent(
        model: FakeModel, channel: FakeChannel, tools: [any Tool], maxSteps: Int = 30,
    ) -> Agent {
        Agent(model: model, channel: channel, tools: tools, maxSteps: maxSteps, logger: .silent) {
            "系統提示"
        }
    }

    func send(_ agent: Agent, _ text: String) async {
        await agent.handleMessage(IncomingMessage(chatID: "1", userID: "42", text: text))
        await agent.drain()
    }

    @Test("工具清單會送給模型")
    func passesToolSpecs() async throws {
        let model = FakeModel(reply: "好")
        let agent = makeAgent(model: model, channel: FakeChannel(), tools: [FakeTool()])
        await send(agent, "A")
        #expect(await model.requests[0].tools.map(\.name) == ["fake_tool"])
    }

    @Test("模型要求用工具時會執行，結果回給模型再繼續")
    func runsToolAndContinues() async throws {
        let tool = FakeTool(outcomes: [.output("工具輸出")])
        let model = FakeModel(replies: [.toolCall("fake_tool", ["value": "x"]), .text("做完了")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, tools: [tool])
        await send(agent, "A")

        #expect(await tool.calls == [["value": "x"]])
        // 中間過程不送給用戶，只送最後的回覆
        #expect(await channel.sentTexts == ["做完了"])
        #expect(
            await model.requests[1].messages == [
                .user("A"),
                Message(
                    role: .assistant,
                    content: [.toolCall(ToolCall(id: "call-1", name: "fake_tool", input: ["value": "x"]))]),
                .toolResults([ToolResult(callID: "call-1", content: "工具輸出")]),
            ])
    }

    @Test("同一輪的多個工具呼叫都會執行，結果順序一致")
    func runsMultipleCalls() async throws {
        let first = FakeTool(name: "one", output: "1")
        let second = FakeTool(name: "two", output: "2")
        let model = FakeModel(replies: [
            .response(
                ModelResponse(
                    content: [
                        .toolCall(ToolCall(id: "a", name: "one")),
                        .toolCall(ToolCall(id: "b", name: "two")),
                    ], stopReason: .toolUse)),
            .text("好"),
        ])
        let agent = makeAgent(model: model, channel: FakeChannel(), tools: [first, second])
        await send(agent, "A")

        #expect(
            await model.requests[1].messages.last
                == .toolResults([
                    ToolResult(callID: "a", content: "1"), ToolResult(callID: "b", content: "2"),
                ]))
    }

    @Test("工具失敗時把錯誤回給模型，不中斷這一輪")
    func reportsToolFailure() async throws {
        let tool = FakeTool(outcomes: [.failure(ToolError.failed("檔案不見了"))])
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("換個方式")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, tools: [tool])
        await send(agent, "A")

        #expect(
            await model.requests[1].messages.last
                == .toolResults([ToolResult(callID: "call-1", content: "檔案不見了", isError: true)]))
        #expect(await channel.sentTexts == ["換個方式"])
    }

    @Test("模型叫了不存在的工具，告訴它沒有這個工具")
    func reportsUnknownTool() async throws {
        let model = FakeModel(replies: [.toolCall("nope"), .text("好")])
        let agent = makeAgent(model: model, channel: FakeChannel(), tools: [FakeTool()])
        await send(agent, "A")

        #expect(
            await model.requests[1].messages.last
                == .toolResults([ToolResult(callID: "call-1", content: "沒有這個工具：nope", isError: true)]))
    }

    @Test("工具沒有輸出時回一句說明，不送空的結果")
    func notesEmptyToolOutput() async throws {
        let tool = FakeTool(outcomes: [.output("")])
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("好")])
        let agent = makeAgent(model: model, channel: FakeChannel(), tools: [tool])
        await send(agent, "A")

        #expect(
            await model.requests[1].messages.last
                == .toolResults([ToolResult(callID: "call-1", content: "（沒有輸出）")]))
    }

    @Test("一直要用工具會停在步數上限，並告訴用戶")
    func stopsAtMaxSteps() async throws {
        let tool = FakeTool(outcomes: Array(repeating: .output("還在做"), count: 10))
        let model = FakeModel(replies: Array(repeating: .toolCall("fake_tool"), count: 10))
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, tools: [tool], maxSteps: 3)
        await send(agent, "A")

        #expect(await model.requests.count == 3)
        #expect(await channel.sentTexts[0].contains("步數上限（3）"))
    }

    @Test("工具跑到一半模型出錯，整輪不留進歷史")
    func discardsHistoryOnFailure() async throws {
        let tool = FakeTool(outcomes: [.output("做好了")])
        let model = FakeModel(replies: [
            .toolCall("fake_tool"), .failure(RuntimeError.message("炸了")), .text("好"),
        ])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, tools: [tool])
        await send(agent, "A")
        #expect(await channel.sentTexts[0].contains("炸了"))

        // 半截的工具呼叫沒有結果，下次會被 API 拒絕，所以整輪都不能留
        await send(agent, "B")
        #expect(await model.requests[2].messages == [.user("B")])
    }

    @Test("終止型工具跑完就結束這一輪，不再問模型")
    func stopsAfterTerminatingTool() async throws {
        let tool = FakeTool(output: "已送出問題", endsTurn: true)
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("不該問到這句")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, tools: [tool])
        await send(agent, "A")

        #expect(await model.requests.count == 1)
        // 問題是工具自己送出去的，這一輪不再送別的訊息給用戶
        #expect(await channel.sentTexts.isEmpty)
    }

    @Test("終止型工具的呼叫和結果都留在歷史裡，下一則訊息接得上")
    func keepsHistoryAfterTerminatingTool() async throws {
        let tool = FakeTool(output: "已送出問題", endsTurn: true)
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("好")])
        let agent = makeAgent(model: model, channel: FakeChannel(), tools: [tool])
        await send(agent, "A")
        await send(agent, "是")

        #expect(
            await model.requests[1].messages == [
                .user("A"),
                Message(role: .assistant, content: [.toolCall(ToolCall(id: "call-1", name: "fake_tool"))]),
                .toolResults([ToolResult(callID: "call-1", content: "已送出問題")]),
                .user("是"),
            ])
    }

    @Test("工具能透過 context 把問題和選項送給用戶")
    func toolCanAskUser() async throws {
        let tool = FakeTool(endsTurn: true)
        let model = FakeModel(replies: [.toolCall("fake_tool")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, tools: [tool])
        await send(agent, "A")

        let context = try #require(await tool.contexts.first)
        try await context.ask("要開始嗎？", ["是", "否"])
        #expect(await channel.sentTexts == ["要開始嗎？"])
        #expect(await channel.sentButtonLabels == [["是", "否"]])
    }

    @Test("工具結果不能當歷史的開頭") func trimKeepsValidStart() async throws {
        let agent = Agent(
            model: FakeModel(replies: []), channel: FakeChannel(), maxHistory: 3, logger: .silent,
        ) { "系統提示" }
        let history: [Message] = [
            .user("A"),
            Message(role: .assistant, content: [.toolCall(ToolCall(id: "x", name: "t"))]),
            .toolResults([ToolResult(callID: "x", content: "ok")]),
            .assistant("好"),
            .user("B"),
        ]
        // 留最後 3 則會從工具結果開頭，再往後丟到遇見用戶自己打的訊息為止
        #expect(await agent.trimmed(history) == [.user("B")])
    }
}
