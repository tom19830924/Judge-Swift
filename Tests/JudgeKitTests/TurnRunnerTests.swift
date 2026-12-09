import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

/// 透過 Agent 端到端驗證：工具迴圈的行為要連同寫進對話、回覆用戶一起看才有意義。
@Suite("一輪推論的工具迴圈")
struct TurnRunnerTests {
    func makeAgent(
        model: FakeModel, channel: FakeChannel, tools: [any Tool], maxSteps: Int = 30,
    ) async throws -> Agent {
        Agent(
            model: model, channel: channel, store: try await SessionStore(path: ":memory:"),
            tools: tools, maxSteps: maxSteps, logger: .silent
        ) { "系統提示" }
    }

    func send(_ agent: Agent, _ text: String) async {
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: text))
        await agent.drain()
    }

    @Test("工具清單會送給模型")
    func passesToolSpecs() async throws {
        let model = FakeModel(reply: "好")
        let agent = try await makeAgent(model: model, channel: FakeChannel(), tools: [FakeTool()])
        await send(agent, "A")
        #expect(await model.requests[0].tools.map(\.name) == ["fake_tool"])
    }

    @Test("模型的回覆存進對話時標上 provider、模型和原文，下一步送出去的就是這份")
    func tagsRepliesWithSource() async throws {
        let call = ToolCall(id: "call-1", name: "fake_tool")
        let reply = ModelResponse(
            content: [.toolCall(call)], raw: [["type": "tool_use", "id": "call-1"]], stopReason: .toolUse)
        let model = FakeModel(provider: "mixroute", model: "claude", replies: [.response(reply), .text("好")])
        let agent = try await makeAgent(
            model: model, channel: FakeChannel(), tools: [FakeTool(outcomes: [.output("x")])])
        await send(agent, "A")

        let stored = await model.requests[1].messages[1]
        #expect(stored.provider == "mixroute")
        #expect(stored.model == "claude")
        #expect(stored.raw == [["type": "tool_use", "id": "call-1"]])
    }

    @Test("模型要求用工具時會執行，結果回給模型再繼續")
    func runsToolAndContinues() async throws {
        let tool = FakeTool(outcomes: [.output("工具輸出")])
        let model = FakeModel(replies: [.toolCall("fake_tool", ["value": "x"]), .text("做完了")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])
        await send(agent, "A")

        #expect(await tool.calls == [["value": "x"]])
        // 中間過程不送給用戶，只送最後的回覆
        #expect(await channel.sentTexts == ["做完了"])
        #expect(
            await model.requests[1].messages.untagged == [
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
        let agent = try await makeAgent(model: model, channel: FakeChannel(), tools: [first, second])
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
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])
        await send(agent, "A")

        #expect(
            await model.requests[1].messages.last
                == .toolResults([ToolResult(callID: "call-1", content: "檔案不見了", isError: true)]))
        #expect(await channel.sentTexts == ["換個方式"])
    }

    @Test("模型叫了不存在的工具，告訴它沒有這個工具")
    func reportsUnknownTool() async throws {
        let model = FakeModel(replies: [.toolCall("nope"), .text("好")])
        let agent = try await makeAgent(model: model, channel: FakeChannel(), tools: [FakeTool()])
        await send(agent, "A")

        #expect(
            await model.requests[1].messages.last
                == .toolResults([ToolResult(callID: "call-1", content: "沒有這個工具：nope", isError: true)]))
    }

    @Test("工具沒有輸出時回一句說明，不送空的結果")
    func notesEmptyToolOutput() async throws {
        let tool = FakeTool(outcomes: [.output("")])
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("好")])
        let agent = try await makeAgent(model: model, channel: FakeChannel(), tools: [tool])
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
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool], maxSteps: 3)
        await send(agent, "A")

        #expect(await model.requests.count == 3)
        #expect(await channel.sentTexts[0].contains("步數上限（3）"))
        // 附一顆按鈕，不用自己打「繼續」
        #expect(await channel.sentButtonLabels[0] == [TurnRunner.continueWord])
    }

    @Test("工具跑到一半模型出錯，做過的事留著，下一則訊息接得上")
    func keepsHistoryOnFailure() async throws {
        let tool = FakeTool(outcomes: [.output("做好了")])
        let model = FakeModel(replies: [
            .toolCall("fake_tool"), .failure(RuntimeError.message("炸了")), .text("好"),
        ])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])
        await send(agent, "A")
        #expect(await channel.sentTexts[0].contains("炸了"))

        // 工具呼叫和它的結果都還在，後面接出錯的備註，用戶的新訊息併進最後那則用戶訊息
        await send(agent, "B")
        let note = TurnRunner.failedNote(RuntimeError.message("炸了"))
        #expect(
            await model.requests[2].messages.untagged == [
                .user("A"),
                Message(role: .assistant, content: [.toolCall(ToolCall(id: "call-1", name: "fake_tool"))]),
                Message(
                    role: .user,
                    content: [
                        .toolResult(ToolResult(callID: "call-1", content: "做好了")), .text(note), .text("B"),
                    ]),
            ])
    }

    @Test("模型在工具呼叫之後才出錯時，缺的結果會補成中斷")
    func repairsDanglingToolCall() async throws {
        // 模型要求用不存在的工具以外的狀況：這裡讓第一次回應就帶呼叫，但工具執行前就中止
        let model = FakeModel(replies: [
            .response(
                ModelResponse(
                    content: [.toolCall(ToolCall(id: "c1", name: "不存在的工具"))], stopReason: .toolUse)),
            .failure(RuntimeError.message("炸了")), .text("好"),
        ])
        let agent = try await makeAgent(model: model, channel: FakeChannel(), tools: [])
        await send(agent, "A")
        await send(agent, "B")

        let messages = await model.requests[2].messages
        // 未知的工具也會產生錯誤結果，呼叫和結果成對，下一則訊息才接得上
        #expect(messages.count == 3)
        #expect(messages[2].role == .user)
    }

    @Test("終止型工具跑完就結束這一輪，不再問模型")
    func stopsAfterTerminatingTool() async throws {
        let tool = FakeTool(output: "已送出問題", endsTurn: true)
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("不該問到這句")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])
        await send(agent, "A")

        #expect(await model.requests.count == 1)
        // 問題是工具自己送出去的，這一輪不再送別的訊息給用戶
        #expect(await channel.sentTexts.isEmpty)
    }

    @Test("終止型工具的呼叫和結果都留在歷史裡，下一則訊息接得上")
    func keepsHistoryAfterTerminatingTool() async throws {
        let tool = FakeTool(output: "已送出問題", endsTurn: true)
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("好")])
        let agent = try await makeAgent(model: model, channel: FakeChannel(), tools: [tool])
        await send(agent, "A")
        await send(agent, "是")

        // 回答併進工具結果那則，維持用戶與模型交替
        #expect(
            await model.requests[1].messages.untagged == [
                .user("A"),
                Message(role: .assistant, content: [.toolCall(ToolCall(id: "call-1", name: "fake_tool"))]),
                Message(
                    role: .user,
                    content: [
                        .toolResult(ToolResult(callID: "call-1", content: "已送出問題")), .text("是"),
                    ]),
            ])
    }

    @Test("工具能透過 context 把問題和選項送給用戶")
    func toolCanAskUser() async throws {
        let tool = FakeTool(endsTurn: true)
        let model = FakeModel(replies: [.toolCall("fake_tool")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])
        await send(agent, "A")

        let context = try #require(await tool.contexts.first)
        try await context.ask("要開始嗎？", ["是", "否"])
        #expect(await channel.sentTexts == ["要開始嗎？"])
        #expect(await channel.sentButtonLabels == [["是", "否"]])
    }

    @Test("模型這一步講的話和問題併成一則，按鈕掛在最後")
    func askCarriesModelPreamble() async throws {
        let tool = FakeTool(endsTurn: true)
        let model = FakeModel(replies: [
            .response(
                ModelResponse(
                    content: [
                        .text("我看完三份資料了，現況有三個缺口。"),
                        .toolCall(ToolCall(id: "call-1", name: "fake_tool")),
                    ],
                    stopReason: .toolUse, rawStopReason: "tool_use"))
        ])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])
        await send(agent, "A")

        let context = try #require(await tool.contexts.first)
        try await context.ask("你想怎麼走？", ["先寫路線圖", "先討論細節"])

        // 跟模型的回應一樣是一則：說明在前、空一行、問句在後
        #expect(await channel.sentTexts == ["我看完三份資料了，現況有三個缺口。\n\n你想怎麼走？"])
        #expect(await channel.sentButtonLabels == [["先寫路線圖", "先討論細節"]])
    }

}
