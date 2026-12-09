import Foundation
import HTTPKit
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
        #expect(second.messages.untagged == [.user("A"), .assistant("一"), .user("B")])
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

    @Test("模型出錯時告訴用戶，並在上下文留下系統備註")
    func reportsModelError() async throws {
        let model = FakeModel(replies: [.failure(RuntimeError.message("炸了")), .text("好")])
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel)
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "A"))
        await agent.drain()
        #expect(await channel.sentTexts[0].contains("炸了"))

        // 失敗的那輪留在紀錄裡，後面接一則備註，下一個模型才知道 A 沒做完；
        // 連續的用戶訊息併成一則，備註剛好把 A 和 B 隔開
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: "B"))
        await agent.drain()
        let note = TurnRunner.failedNote(RuntimeError.message("炸了"))
        #expect(
            await model.requests[1].messages
                == [Message(role: .user, content: [.text("A"), .text(note), .text("B")])])
    }

    @Test("模型不能關推理時講白話、告訴用戶怎麼改；其他錯誤照原文")
    func explainsThinkingError() {
        let body = #"{"error":{"message":"\"thinking.type.disabled\" is not supported for this model."}}"#
        #expect(TurnRunner.explain(HTTPError.status(code: 400, body: body)).contains("這個模型不能關推理"))
        #expect(TurnRunner.explain(HTTPError.status(code: 500, body: "x")) == "HTTP 500：x")
    }

    @Test("出錯的備註只寫錯誤種類，不放整段回應本文")
    func failedNoteKind() {
        let note = TurnRunner.failedNote(HTTPError.status(code: 500, body: "{\"error\": \"很長的內容\"}"))
        #expect(note == "[系統備註] 上一輪處理時出錯（HTTP 500），沒有做完。")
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
    let provider = "fake"
    let model = "slow-model"
    let delay: Duration

    func complete(_ request: ModelRequest) async throws -> ModelResponse {
        try await Task.sleep(for: delay)
        return ModelResponse(text: "想完了", stopReason: .end)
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
        #expect(try await store.messages(of: recent[0].id).untagged == [.user("幫我看一下程式"), .assistant("你好")])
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
        #expect(await model.requests[0].messages.untagged == [.user("甲"), .assistant("一"), .user("丙")])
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

    @Test("工具執行期間插話再按停止，之後打的字照樣會處理")
    func keepsWorkingAfterInterjectionAndStop() async throws {
        let (tool, model) = slowTurn()
        let channel = FakeChannel()
        let agent = try await makeAgent(model: model, channel: channel, tools: [tool])

        await agent.handleMessage(message("做事"))
        try await waitUntil { await tool.calls.count == 1 }
        // 這句排進一個開著的批次，喊停時跟著被丟掉
        await agent.handleMessage(message("等一下"))
        await agent.handleMessage(stopPress())
        await agent.drain()

        // 以前這句會被併進那個已經丟掉的批次，永遠不會被處理
        await agent.handleMessage(message("換一件事"))
        await agent.drain()

        let asked = await model.requests.flatMap(\.messages).map(\.text)
        #expect(asked.contains { $0.contains("換一件事") }, "喊停之後打的字沒有被處理")
        #expect(asked.contains { $0.contains("等一下") } == false, "喊停之前排隊的訊息不該被處理")
        #expect(await channel.sentTexts.contains("中止之後不該送出這句"))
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
        .toolResult(ToolResult(callID: callID, content: TurnRunner.skippedNote, isError: true))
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
