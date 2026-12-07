import Foundation
import JudgeKit
import TestSupport
import Testing

@testable import JudgeKit

@Suite("Agent")
struct AgentTests {
    func makeAgent(model: FakeModel, channel: FakeChannel) async throws -> Agent {
        // 測試不印 log，免得蓋掉測試結果；對話存在記憶體資料庫，測試之間互不影響
        Agent(
            model: model, channel: channel, store: try await SessionStore(path: ":memory:"),
            logger: .silent
        ) { "系統提示" }
    }

    @Test("收到訊息會問模型並把回覆送回同一個聊天室")
    func repliesToMessage() async throws {
        let model = FakeModel(reply: "你好")
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "嗨"))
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
        let agent = try await makeAgent(model: model, channel: channel)
        // 分兩次送出：連打的話會併成同一批，變成只有一次請求（見「連打的訊息併成一批」）
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "A"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "B"))
        await agent.drain()

        let second = try #require(await model.requests.last)
        #expect(second.messages == [.user("A"), .assistant("一"), .user("B")])
    }

    @Test("不同聊天室的歷史互不干擾")
    func separatesChats() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "A"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage.typed(chatID: "2", text: "B"))
        await agent.drain()

        #expect(await model.requests[1].messages == [.user("B")])
    }

    @Test("模型出錯時告訴用戶，而且不污染歷史")
    func reportsModelError() async throws {
        let model = FakeModel(replies: [.failure(RuntimeError.message("炸了")), .text("好")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "A"))
        await agent.drain()
        #expect(await channel.sentTexts[0].contains("炸了"))

        // 失敗的那輪留在紀錄裡，下一則訊息接得上（連續的用戶訊息併成一則）
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "B"))
        await agent.drain()
        #expect(
            await model.requests[1].messages == [Message(role: .user, content: [.text("A"), .text("B")])])
    }

    @Test("模型回空字串時說明原因，不送空訊息")
    func handlesEmptyReply() async throws {
        let model = FakeModel(replies: [
            .response(ModelResponse(text: "  ", stopReason: .maxTokens, rawStopReason: "max_tokens"))
        ])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "A"))
        await agent.drain()
        #expect(await channel.sentTexts[0].contains("max_tokens"))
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
        // 加指令時 Agent.commands 和 runCommand 的分支要一起改，這個測試就是防呆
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

    @Test("連打的訊息併成一批，一起推論只回一次")
    func batchesRapidMessages() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二"), .text("三")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)
        for text in ["A", "B", "C"] {
            await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: text))
        }
        await agent.drain()

        // 連打三則就回三次很吵，而且前兩次的回覆是在看不到後面那兩則的情況下產生的
        #expect(await channel.sentTexts == ["一"])
        #expect(await model.requests.count == 1)
        let asked = try #require(await model.requests.first).messages.map(\.text).joined()
        #expect(asked.contains("A") && asked.contains("B") && asked.contains("C"))
    }

    @Test("分開傳的訊息還是分開處理，順序不變")
    func processesSeparateMessagesInOrder() async throws {
        let model = FakeModel(replies: [.text("一"), .text("二")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "A"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "B"))
        await agent.drain()
        #expect(await channel.sentTexts == ["一", "二"])
    }

    @Test("每一輪都送一則狀態訊息，全程只改寫那一則")
    func reportsProgress() async throws {
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("做完了")])
        let channel = FakeChannel()
        let agent = Agent(
            model: model, channel: channel, store: try await SessionStore(path: ":memory:"),
            tools: [FakeTool(duration: .milliseconds(60))], statusTick: .milliseconds(10),
            logger: .silent
        ) { "系統提示" }
        await agent.handleMessage(
            IncomingMessage.typed(chatID: "1", text: "做一件久一點的事"))
        await agent.drain()

        let latest = try #require(await channel.finalStatuses.first)
        // 兩步：第一步要用工具，第二步才講完話
        #expect(latest.hasPrefix("✅ 完成 · 2 步 · "))
        #expect(await channel.statuses.count == 1)
    }

    @Test("送出請求給模型時就更新成那一步，不必等回應")
    func reportsStepBeforeResponse() async throws {
        // 真正久的是等模型回應，所以這段期間就要看得出做到第幾步
        let model = SlowModel(delay: .milliseconds(500))
        let channel = FakeChannel()
        let agent = Agent(
            model: model, channel: channel, store: try await SessionStore(path: ":memory:"),
            statusTick: .milliseconds(10), logger: .silent
        ) { "系統提示" }
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "想一下"))

        try await waitUntil { await channel.finalStatuses.first?.contains("步驟 1") == true }
        // 模型還沒回應，狀態訊息就已經講出做到哪一步了
        #expect(await channel.sentTexts.isEmpty)
        await agent.drain()
    }
}

/// 回應前先卡一段時間的模型，用來觀察「等模型回應」期間的狀態訊息
private struct SlowModel: ModelClient {
    let model = "slow-model"
    let delay: Duration

    func complete(_ request: ModelRequest) async throws -> ModelResponse {
        try await Task.sleep(for: delay)
        return ModelResponse(text: "想完了", stopReason: .end)
    }
}

@Suite("Agent 的工具迴圈")
struct AgentToolLoopTests {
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
        #expect(await channel.sentButtonLabels[0] == [Agent.continueWord])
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

        // 工具呼叫和它的結果都還在，用戶的新訊息併進最後那則用戶訊息
        await send(agent, "B")
        #expect(
            await model.requests[2].messages == [
                .user("A"),
                Message(role: .assistant, content: [.toolCall(ToolCall(id: "call-1", name: "fake_tool"))]),
                Message(
                    role: .user,
                    content: [
                        .toolResult(ToolResult(callID: "call-1", content: "做好了")), .text("B"),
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
            await model.requests[1].messages == [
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

@Suite("Agent 的對話管理")
struct AgentSessionTests {
    func makeAgent(
        model: FakeModel, channel: FakeChannel, store: SessionStore,
    ) -> Agent {
        Agent(model: model, channel: channel, store: store, logger: .silent) { "系統提示" }
    }

    func send(_ agent: Agent, _ text: String) async {
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: text))
        await agent.drain()
    }

    @Test("對話會寫進資料庫，標題取第一句話")
    func persistsConversation() async throws {
        let store = try await SessionStore(path: ":memory:")
        let agent = makeAgent(model: FakeModel(reply: "你好"), channel: FakeChannel(), store: store)
        await send(agent, "幫我看一下程式")

        let recent = try await store.recentSessions(chatID: "1", limit: 10)
        #expect(recent.count == 1)
        #expect(recent[0].title == "幫我看一下程式")
        #expect(try await store.messages(of: recent[0].id) == [.user("幫我看一下程式"), .assistant("你好")])
    }

    @Test("/rename 帶名稱時直接寫進資料庫，不呼叫模型")
    func renameWithArgument() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [.text("你好")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "幫我看一下程式")
        await send(agent, "/rename  重構  計畫 ")

        #expect(await model.requests.count == 1)
        #expect(await channel.sentTexts.last == "已命名為：重構 計畫")
        let recent = try await store.recentSessions(chatID: "1", limit: 10)
        #expect(recent[0].title == "重構 計畫")
    }

    @Test("/rename 不帶名稱時請模型取，問答不進對話紀錄")
    func renameAsksModel() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [.text("你好"), .text("「重構計畫」。")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "幫我看一下程式")
        await send(agent, "/rename")

        // 取名那次是獨立請求：不帶工具、也不帶原本的對話
        let titleRequest = await model.requests[1]
        #expect(titleRequest.tools.isEmpty)
        #expect(titleRequest.messages.count == 1)
        #expect(titleRequest.messages[0].text.contains("用戶：幫我看一下程式"))

        #expect(await channel.sentTexts.last == "已命名為：重構計畫")
        let recent = try await store.recentSessions(chatID: "1", limit: 10)
        #expect(recent[0].title == "重構計畫")
        // 問答沒有寫進紀錄，下一輪推論看不到它
        #expect(try await store.messages(of: recent[0].id) == [.user("幫我看一下程式"), .assistant("你好")])
    }

    @Test("/rename 之後的推論不會帶到取名的問答")
    func renameKeepsContextClean() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [.text("你好"), .text("重構計畫"), .text("好")])
        let agent = makeAgent(model: model, channel: FakeChannel(), store: store)
        await send(agent, "甲")
        await send(agent, "/rename")
        await send(agent, "乙")

        #expect(await model.requests[2].messages == [.user("甲"), .assistant("你好"), .user("乙")])
    }

    @Test("還沒有對話內容時 /rename 不呼叫模型")
    func renameWithoutSession() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "/rename")

        #expect(await model.requests.isEmpty)
        #expect(await channel.sentTexts == ["目前沒有對話內容，無法命名。"])
    }

    @Test("模型沒給出名稱時提示用戶自己指定，標題不變")
    func renameWithEmptyModelReply() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [.text("你好"), .text("「」")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "幫我看一下程式")
        await send(agent, "/rename")

        #expect(await channel.sentTexts.last?.contains("模型沒有給出名稱") == true)
        let recent = try await store.recentSessions(chatID: "1", limit: 10)
        #expect(recent[0].title == "幫我看一下程式")
    }

    @Test("取名的請求失敗時講出原因，標題不變")
    func renameReportsModelError() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [.text("你好"), .failure(RuntimeError.message("炸了"))])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "幫我看一下程式")
        await send(agent, "/rename")

        #expect(await channel.sentTexts.last?.contains("炸了") == true)
        let recent = try await store.recentSessions(chatID: "1", limit: 10)
        #expect(recent[0].title == "幫我看一下程式")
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

    @Test("/resume 列出最近的對話，按鈕顯示標題、按下去送出編號")
    func resumeListsSessions() async throws {
        // 清單照最後活動時間排序，所以兩段要有先後之分
        let clock = StepClock()
        let store = try await SessionStore(path: ":memory:", now: clock.read)
        let model = FakeModel(replies: [.text("一"), .text("二")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "甲")
        await send(agent, "/new")
        clock.advance(60)
        await send(agent, "乙")
        await send(agent, "/resume")

        let buttons = try #require(await channel.sentButtons.last)
        #expect(buttons.map(\.payload) == ["/resume 1", "/resume 2"])
        // 目前在「乙」這段，清單上要標出來
        #expect(buttons[0].label.hasPrefix("▶ 乙"))
        #expect(buttons[1].label.hasPrefix("甲"))
    }

    @Test("/resume 編號切回舊的對話，上下文跟著回來")
    func resumeSwitchesBack() async throws {
        let clock = StepClock()
        let store = try await SessionStore(path: ":memory:", now: clock.read)
        let model = FakeModel(replies: [.text("一"), .text("二"), .text("三")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "甲")
        await send(agent, "/new")
        clock.advance(60)
        await send(agent, "乙")
        await send(agent, "/resume 2")
        await send(agent, "丙")

        #expect(await channel.sentTexts.contains { $0.contains("已切換到：「甲」") })
        #expect(await model.requests[2].messages == [.user("甲"), .assistant("一"), .user("丙")])
    }

    @Test("/resume 給不存在的編號會講清楚")
    func resumeRejectsBadNumber() async throws {
        let store = try await SessionStore(path: ":memory:")
        let channel = FakeChannel()
        let agent = makeAgent(model: FakeModel(reply: "一"), channel: channel, store: store)
        await send(agent, "甲")
        await send(agent, "/resume 9")
        #expect(await channel.sentTexts.last?.contains("沒有編號 9") == true)
    }

    @Test("還沒有任何對話時 /resume 說沒得恢復")
    func resumeWithoutSessions() async throws {
        let store = try await SessionStore(path: ":memory:")
        let channel = FakeChannel()
        let agent = makeAgent(model: FakeModel(replies: []), channel: channel, store: store)
        await send(agent, "/resume")
        #expect(await channel.sentTexts == ["還沒有可以恢復的對話。"])
    }

    @Test("切到已經在的那段會直接講，不重讀")
    func resumeSameSession() async throws {
        let store = try await SessionStore(path: ":memory:")
        let channel = FakeChannel()
        let agent = makeAgent(model: FakeModel(reply: "一"), channel: channel, store: store)
        await send(agent, "甲")
        await send(agent, "/resume 1")
        #expect(await channel.sentTexts.last?.contains("已經在這段了") == true)
    }

    @Test("別的聊天室的對話不會出現在清單裡")
    func resumeIsScopedToChat() async throws {
        let store = try await SessionStore(path: ":memory:")
        let channel = FakeChannel()
        let agent = makeAgent(
            model: FakeModel(replies: [.text("一"), .text("二")]), channel: channel, store: store)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "甲"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage.typed(chatID: "2", text: "乙"))
        await agent.drain()
        await agent.handleMessage(IncomingMessage.typed(chatID: "2", text: "/resume"))
        await agent.drain()

        let buttons = try #require(await channel.sentButtons.last)
        #expect(buttons.count == 1)
        #expect(buttons[0].label.contains("乙"))
    }

    @Test("重啟後接回每個聊天室最近的對話，並通知用戶")
    func restoresOnStartup() async throws {
        let store = try await SessionStore(path: ":memory:")
        let first = makeAgent(
            model: FakeModel(replies: [.text("一"), .text("二")]), channel: FakeChannel(), store: store)
        await first.handleMessage(IncomingMessage.typed(chatID: "1", text: "甲"))
        await first.drain()
        await first.handleMessage(IncomingMessage.typed(chatID: "2", text: "乙"))
        await first.drain()

        // 換一個 Agent 代表重新啟動，資料庫是同一個
        let channel = FakeChannel()
        let model = FakeModel(replies: [.text("三")])
        let restarted = makeAgent(model: model, channel: channel, store: store)
        await restarted.restoreAll()

        #expect(await channel.sentTexts.count == 2)
        #expect(await channel.sentTexts.allSatisfy { $0.contains("已重新啟動") })

        // 接回來的上下文要能繼續用
        await restarted.handleMessage(IncomingMessage.typed(chatID: "1", text: "丙"))
        await restarted.drain()
        #expect(await model.requests[0].messages == [.user("甲"), .assistant("一"), .user("丙")])
    }

    @Test("沒有舊對話時重啟不發任何訊息")
    func restoreWithoutHistory() async throws {
        let store = try await SessionStore(path: ":memory:")
        let channel = FakeChannel()
        let agent = makeAgent(model: FakeModel(replies: []), channel: channel, store: store)
        await agent.restoreAll()
        #expect(await channel.sent.isEmpty)
    }
}

@Suite("Agent 的中止")
struct AgentStopTests {
    func makeAgent(
        model: FakeModel, channel: FakeChannel, tools: [any Tool] = [],
    ) async throws -> Agent {
        Agent(
            model: model, channel: channel, store: try await SessionStore(path: ":memory:"),
            tools: tools, statusTick: .milliseconds(10), logger: .silent
        ) { "系統提示" }
    }

    func message(_ text: String) -> IncomingMessage {
        IncomingMessage.typed(chatID: "1", text: text)
    }

    /// 按下狀態訊息上的停止按鈕
    func stopPress() -> IncomingMessage {
        IncomingMessage(chatID: "1", userID: "42", text: "", control: .stop)
    }

    /// 會跑很久的一輪：模型先叫工具，工具卡住不回來
    func slowTurn() -> (FakeTool, FakeModel) {
        (
            FakeTool(duration: .seconds(30)),
            FakeModel(replies: [.toolCall("fake_tool"), .text("中止之後不該送出這句")])
        )
    }

    @Test("按下停止會中止正在跑的那一輪")
    func cancelsRunningTurn() async throws {
        let (tool, model) = slowTurn()
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await tool.calls.count == 1 }
        await agent.handleMessage(stopPress())
        await agent.drain()

        let texts = await channel.sentTexts
        #expect(texts.contains("⏹ 已中止。"))
        #expect(texts.contains("中止之後不該送出這句") == false, "中止之後還是把模型的回覆送出去了")
    }

    @Test("中止不會排隊，不用等那一輪跑完")
    func doesNotQueueBehindTheRunningTurn() async throws {
        let (tool, model) = slowTurn()
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await tool.calls.count == 1 }
        await agent.handleMessage(stopPress())

        // 不呼叫 drain：中止必須在那一輪還卡著的時候就回應，排進佇列的話這裡會等不到
        try await waitUntil { await channel.sentTexts.contains("⏹ 已中止。") }
        await agent.drain()
    }

    @Test("狀態訊息收在「已中止」，不會留下停在半路的處理中")
    func statusEndsAsCancelled() async throws {
        let (tool, model) = slowTurn()
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await channel.finalStatuses.isEmpty == false }
        await agent.handleMessage(stopPress())
        await agent.drain()

        #expect(await channel.finalStatuses.first?.contains("⏹ 已中止") == true)
    }

    @Test("中止時連排隊中的訊息一起丟掉")
    func dropsQueuedMessages() async throws {
        let (tool, model) = slowTurn()
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await tool.calls.count == 1 }
        // 這則排在後面，用戶喊停之後就不該再做
        await agent.handleMessage(message("還有這件事"))
        await agent.handleMessage(stopPress())
        await agent.drain()

        let asked = await model.requests.flatMap(\.messages).map(\.text)
        #expect(asked.contains { $0.contains("還有這件事") } == false, "排隊中的訊息在中止之後還是被處理了")
    }

    @Test("中止後上下文留下系統備註，模型下一輪不會自己接著做")
    func leavesStoppedNote() async throws {
        let tool = FakeTool(duration: .seconds(30))
        let model = FakeModel(
            replies: [.toolCall("fake_tool"), .text("不該出現"), .text("收到")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await tool.calls.count == 1 }
        await agent.handleMessage(stopPress())
        await agent.drain()

        // 中止之後的下一則訊息，送出去的上下文裡要看得到那則備註
        await agent.handleMessage(message("再來"))
        await agent.drain()
        let latest = try #require(await model.requests.last)
        #expect(latest.messages.contains { $0.text.contains("[系統備註]") })
    }

    @Test("中止時同一步還沒輪到的工具不會執行")
    func skipsRemainingToolCalls() async throws {
        let slow = FakeTool(name: "slow_tool", duration: .seconds(30))
        let fast = FakeTool(name: "fast_tool")
        let model = FakeModel(replies: [
            .response(
                ModelResponse(
                    content: [
                        .toolCall(ToolCall(id: "call-1", name: "slow_tool")),
                        .toolCall(ToolCall(id: "call-2", name: "fast_tool")),
                    ],
                    stopReason: .toolUse, rawStopReason: "tool_use")),
            .text("收到"),
        ])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [slow, fast])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await slow.calls.count == 1 }
        await agent.handleMessage(stopPress())
        await agent.drain()

        #expect(await fast.calls.isEmpty, "喊停之後同一步剩下的工具還是被執行了")
        // 沒跑的那個也要有結果，否則下一次請求會被 API 拒絕
        await agent.handleMessage(message("再來"))
        await agent.drain()
        let latest = try #require(await model.requests.last)
        #expect(latest.messages.contains { $0.content.contains(skipped("call-2")) })
    }

    func skipped(_ callID: String) -> ContentBlock {
        .toolResult(ToolResult(callID: callID, content: Agent.skippedNote, isError: true))
    }

    @Test("推論期間狀態訊息掛著停止按鈕，收尾時移除")
    func statusCarriesStopButton() async throws {
        let model = FakeModel(replies: [.text("好了")], duration: .milliseconds(50))
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)

        await agent.handleMessage(message("做事"))
        await agent.drain()

        let controls = try #require(await channel.statusControls.first)
        #expect(controls.first == [.stop], "推論中看不到停止按鈕")
        #expect(controls.last == [], "做完了停止按鈕還留著")
    }

    @Test("打 /stop 不再是指令，跟其他不認識的指令一樣")
    func typedStopIsNotACommand() async throws {
        let channel = FakeChannel()
        let agent = try await makeAgent(model: FakeModel(replies: []), channel: channel)

        await agent.handleMessage(message("/stop"))
        await agent.drain()

        #expect(await channel.sentTexts.first?.contains("不認識的指令") == true)
        #expect(Agent.commands.contains { $0.name == "stop" } == false)
    }

    @Test("沒有正在處理的工作時講清楚")
    func explainsWhenNothingIsRunning() async throws {
        let channel = FakeChannel()
        let agent = try await makeAgent(model: FakeModel(replies: []), channel: channel)

        await agent.handleMessage(stopPress())
        await agent.drain()

        #expect(await channel.sentTexts == ["現在沒有正在處理的工作。"])
    }

    @Test("中止之後還能繼續對話")
    func keepsWorkingAfterStop() async throws {
        let (tool, model) = slowTurn()
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await tool.calls.count == 1 }
        await agent.handleMessage(stopPress())
        await agent.drain()

        await agent.handleMessage(message("換一件事"))
        await agent.drain()
        #expect(await channel.sentTexts.contains("中止之後不該送出這句"), "中止只該停掉那一輪，不是停掉整個代理人")
    }
}

@Suite("Agent 的插話")
struct AgentInterjectionTests {
    func makeAgent(
        model: FakeModel, channel: FakeChannel, tools: [any Tool] = [],
    ) async throws -> Agent {
        Agent(
            model: model, channel: channel, store: try await SessionStore(path: ":memory:"),
            tools: tools, statusTick: .milliseconds(10), logger: .silent
        ) { "系統提示" }
    }

    func message(_ text: String) -> IncomingMessage {
        IncomingMessage.typed(chatID: "1", text: text)
    }

    @Test("工具執行期間傳來的訊息，下一步就併進上下文")
    func mergesWhileToolRuns() async throws {
        let tool = FakeTool(duration: .milliseconds(300))
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("做完了")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("重構整個專案"))
        try await waitUntil { await tool.calls.count == 1 }
        await agent.handleMessage(message("補充：不要動 Package.swift"))
        await agent.drain()

        let requests = await model.requests
        #expect(requests.count == 2, "插話不該讓它重新推論一次")
        let second = try #require(requests.last).messages.map(\.text).joined()
        #expect(second.contains("不要動 Package.swift"), "插話沒有在下一步被併進去")
    }

    @Test("插話只回一次，不會變成另外一輪")
    func interjectionDoesNotStartASecondTurn() async throws {
        let tool = FakeTool(duration: .milliseconds(300))
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("做完了")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("重構整個專案"))
        try await waitUntil { await tool.calls.count == 1 }
        await agent.handleMessage(message("補充一句"))
        await agent.drain()

        #expect(await channel.sentTexts == ["做完了"])
    }

    @Test("插話不會卡在半截的工具呼叫中間，上下文的形狀仍然合法")
    func keepsHistoryShapeValid() async throws {
        let tool = FakeTool(duration: .milliseconds(300))
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("做完了")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await tool.calls.count == 1 }
        await agent.handleMessage(message("插一句"))
        await agent.drain()

        // 工具呼叫的下一則一定要是帶工具結果的用戶訊息，插話只能併進那一則，
        // 不能自己插在中間——插錯位置的話 API 會整個拒絕
        let messages = try #require(await model.requests.last).messages
        #expect(messages.map(\.role) == [.user, .assistant, .user])
        #expect(messages.last?.text.contains("插一句") == true)
    }

    @Test("工具執行期間連打多則，一次全部併進去")
    func mergesSeveralInterjections() async throws {
        let tool = FakeTool(duration: .milliseconds(300))
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("做完了")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await tool.calls.count == 1 }
        await agent.handleMessage(message("補充一"))
        await agent.handleMessage(message("補充二"))
        await agent.drain()

        let second = try #require(await model.requests.last).messages.map(\.text).joined()
        #expect(second.contains("補充一") && second.contains("補充二"))
        #expect(await model.requests.count == 2)
    }

    @Test("等模型回應的期間插話，那次請求作廢，重新帶著新訊息問一次")
    func interruptsTheModelRequest() async throws {
        let model = FakeModel(replies: [.text("回答")], duration: .milliseconds(300))
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)

        await agent.handleMessage(message("第一句"))
        try await waitUntil { await model.requests.count == 1 }
        await agent.handleMessage(message("等等，補一句"))
        await agent.drain()

        // 問了兩次（第一次作廢），但用戶只收到一次回覆
        #expect(await model.requests.count == 2)
        #expect(await channel.sentTexts == ["回答"])
        // 真正重要的是：送出去的那次看得到補充
        let second = try #require(await model.requests.last).messages.map(\.text).joined()
        #expect(second.contains("第一句") && second.contains("補一句"))
    }

    @Test("被打斷的那一輪，狀態訊息說明是重新推論，不會留在半路")
    func interruptedStatusIsExplained() async throws {
        let model = FakeModel(replies: [.text("舊的答案"), .text("新的答案")], duration: .milliseconds(300))
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)

        await agent.handleMessage(message("第一句"))
        try await waitUntil { await channel.statuses.isEmpty == false }
        await agent.handleMessage(message("等等，補一句"))
        await agent.drain()

        #expect(await channel.finalStatuses.first?.contains("🔀 收到新訊息") == true)
    }

    @Test("工具執行期間插話，狀態訊息馬上回報收到，接走之後那行就消失")
    func statusAcknowledgesInterjection() async throws {
        let tool = FakeTool(duration: .milliseconds(300))
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("做完了")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await tool.calls.count == 1 }
        await agent.handleMessage(message("補一句"))
        // 不等工具跑完：回報收到要在那句話被看到之前
        try await waitUntil {
            await channel.statuses.first?.contains { $0.contains(TurnStatus.waitingText(1)) } == true
        }
        #expect(await tool.calls.count == 1)
        await agent.drain()

        // 被接走之後的下一次改寫（送出第 2 步的請求時）就不再顯示
        let history = try #require(await channel.statuses.first)
        let shown = try #require(history.firstIndex { $0.contains("📝") })
        #expect(history[(shown + 1)...].contains { $0.contains("步驟 2") && !$0.contains("📝") })
    }

    @Test("插話不會把正在跑的指令殺掉")
    func doesNotKillRunningTool() async throws {
        let tool = FakeTool(duration: .milliseconds(300))
        let model = FakeModel(replies: [.toolCall("fake_tool"), .text("做完了")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await tool.calls.count == 1 }
        await agent.handleMessage(message("補一句"))
        await agent.drain()

        // 工具跑完了才繼續，不是被中斷：中斷的話工具結果會是「已被中止」
        let second = try #require(await model.requests.last).messages.map(\.text).joined()
        #expect(second.contains("已被中止") == false, "插話把跑到一半的指令殺掉了")
        #expect(await channel.sentTexts == ["做完了"])
    }
}
