import Foundation
import Foundry
import HTTPKit

/// 一輪推論要 ``Agent`` 配合的兩件事。
///
/// 兩件都牽涉到「推論期間又收到新訊息」，那是 Agent 收訊息那一側才看得到的事，
/// 所以由 Agent 實作，``TurnRunner`` 不用認識佇列和批次。
protocol TurnHost: Sendable {
    /// 拿走這一輪執行期間排進來、還沒併進上下文的插話
    func takeWaiting(chatID: String) async -> [String]
    /// 問模型。期間收到新訊息會中止這次請求並回傳 nil，呼叫端要放棄這一輪；
    /// 被停止按鈕取消時照樣丟出 `CancellationError`。
    func interruptible(
        chatID: String, _ request: @escaping @Sendable () async throws -> ModelResponse
    ) async throws -> ModelResponse?
}

/// 一輪推論：把一批用戶訊息寫進對話，反覆問模型、跑工具，直到模型給出最終回覆，再收尾。
///
/// 一輪是「用戶發一批訊息 → 中間多次請求模型、跑工具 → 回覆用戶」，每一次請求模型叫一步。
/// 中間的過程只留在對話紀錄裡，只有最後的文字會送給用戶。
struct TurnRunner: Sendable {
    /// 每個聊天室目前的模型。一輪開始時讀一次，整輪都用同一個：
    /// 換模型的指令排在這一輪後面，不會換到一半
    let models: ModelSelection
    let channel: any Channel
    let conversations: Conversations
    /// 模型能用的工具，用名稱查
    let tools: [String: any Tool]
    let toolSpecs: [ToolSpec]
    /// 每次推論都重讀，改完 IDENTITY.md 不用重啟
    let systemPrompt: @Sendable () -> String
    /// 一輪最多做幾步，防止工具迴圈停不下來
    let maxSteps: Int
    let typing: TypingIndicator
    let logger: Logger

    /// 撞到步數上限時，那顆按鈕送出的字。等同用戶自己打，所以不需要額外的指令。
    static let continueWord = "繼續"

    /// 喊停時還沒輪到的工具呼叫，用這句當結果
    static let skippedNote = "（已中止，沒有執行）"
    /// 中止後寫進上下文的系統備註
    static let stoppedNote =
        "[系統備註] 上一輪處理被用戶按停止中止，沒有做完。除非用戶要求，不要接著做；"
        + "也不要回應或複述這則備註，直接處理用戶接下來的訊息。"

    /// 出錯後寫進上下文的系統備註。只說發生了什麼，不叫模型補做：
    /// 用戶可能重送同一件事，也可能已經改問別的，交給接手的模型判斷。
    static func failedNote(_ error: any Error) -> String {
        "[系統備註] 上一輪處理時出錯（\(failureKind(error))），沒有做完。"
    }

    /// 給用戶看的錯誤說明。看得出原因、而且用戶自己改得掉的，講成白話和怎麼改；其他照原文
    static func explain(_ error: any Error) -> String {
        // 有些模型（例如 Opus 5.5）不能關推理，/models 選了「關」要到對話時才會被拒絕
        if case HTTPError.status(400, let body) = error, body.contains("thinking.type.disabled") {
            return "這個模型不能關推理。用 /models 重新選這個模型，推理選「開」或「預設」。（HTTP 400）"
        }
        return error.readableMessage
    }

    /// 錯誤的種類，例如「HTTP 500」。不放回應本文：那段很長，對模型也沒用
    static func failureKind(_ error: any Error) -> String {
        switch error {
        case HTTPError.status(let code, _): return "HTTP \(code)"
        case HTTPError.transport: return "連線失敗"
        case HTTPError.decoding: return "回應格式錯誤"
        case ModelError.contextTooLong: return "對話超過模型的上下文上限"
        case ModelError.invalidResponse: return "模型回應格式錯誤"
        default: return String(error.readableMessage.prefix(80))
        }
    }

    init(
        models: ModelSelection, channel: any Channel, conversations: Conversations, tools: [any Tool],
        systemPrompt: @escaping @Sendable () -> String, maxSteps: Int, typing: TypingIndicator,
        logger: Logger,
    ) {
        self.models = models
        self.channel = channel
        self.conversations = conversations
        self.tools = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { _, last in last })
        self.toolSpecs = tools.map(\.spec)
        self.systemPrompt = systemPrompt
        self.maxSteps = maxSteps
        self.typing = typing
        self.logger = logger
    }

    /// 處理一批用戶訊息，包含出錯和被中止時的收尾。
    ///
    /// 呼叫端要把它放在可以取消的 Task 裡跑：停止按鈕取消的就是那個 Task。
    func run(
        chatID: String, texts: [String], status: TurnStatus, started: ContinuousClock.Instant,
        host: some TurnHost,
    ) async {
        let typing = self.typing.start(chatID: chatID)
        defer { typing.cancel() }

        let turnLog = TurnLog(logger: logger, chatID: chatID)
        var stats = TurnStats()
        await status.start()
        turnLog.start()
        do {
            let model = await models.current(chatID: chatID).client
            let outcome = try await runSteps(
                texts: texts, chatID: chatID, model: model, log: turnLog, status: status, stats: &stats,
                host: host)
            await status.finish(outcome)
            turnLog.finish(
                steps: stats.steps, elapsed: ContinuousClock.now - started, newTokens: stats.newTokens)
        } catch {
            // 已經寫進資料庫的部分留著，但記憶體裡的上下文可能停在半截的工具呼叫上，
            // 補成「中斷」才不會讓下一則訊息被 API 拒絕
            await conversations.repair(chatID: chatID)
            // 被中止不是出錯。狀態訊息和給用戶的回報都由 Agent 的 stopNow 那側做：
            // 這個 Task 已經被取消，送訊息出去只會再失敗一次
            guard !(error is CancellationError || Task.isCancelled) else {
                await noteStopped(chatID: chatID)
                turnLog.finish(
                    steps: stats.steps, elapsed: ContinuousClock.now - started, error: "已被用戶中止")
                return
            }
            await status.finish(.failed(error.readableMessage))
            turnLog.finish(
                steps: stats.steps, elapsed: ContinuousClock.now - started,
                error: error.readableMessage)
            // 「出錯了」只有用戶看得到，模型也要知道：否則下一輪它看到的是一則沒有回覆的用戶訊息，
            // 會跟下一則併在一起讀，分不出上一件事其實沒做完。只寫事實，接下來怎麼做交給模型判斷
            try? await conversations.append(.user(Self.failedNote(error)), chatID: chatID)
            try? await channel.send(chatID: chatID, text: "出錯了：\(Self.explain(error))")
        }
    }

    /// 寫入用戶的訊息，再問模型，模型要用工具就執行再問，直到它給出最終回覆。
    /// 對話紀錄的寫入和每一步的 log 都在這裡；一輪的開始、結束和出錯由 ``run`` 處理。
    /// 回傳怎麼收尾的，狀態訊息才能把「做完了」和「步數用完了」分開講。
    func runSteps(
        texts: [String], chatID: String, model: any ModelClient, log: TurnLog, status: TurnStatus,
        stats: inout TurnStats, host: some TurnHost,
    ) async throws -> TurnStatus.Outcome {
        try await conversations.startIfNeeded(chatID: chatID, firstText: texts.first ?? "")

        // 還沒寫進對話的用戶訊息：一開始是這一輪的訊息，之後每一步再加上中途插進來的
        var incoming = texts
        for step in 1...max(maxSteps, 1) {
            // 中途插進來的訊息在每一步送出之前併進來，不用等這一輪做完。
            // 放在一步的開頭是因為此刻上下文一定是完整的：上一步的工具結果已經寫回去了，
            // 不會把用戶的話插在半截的工具呼叫中間（那樣 API 會拒絕）。
            // 不能放在一步的結尾：最後一步拿走的話，沒有下一步可以寫，訊息就不見了。
            let waiting = await host.takeWaiting(chatID: chatID)
            if !waiting.isEmpty { logger.log(tag: chatID, "把 \(waiting.count) 則新訊息併進這一輪") }
            // 連續的用戶訊息在上下文裡會併成一則（``Conversations/append(_:chatID:)``）
            for text in incoming + waiting { try await conversations.append(.user(text), chatID: chatID) }
            incoming = []

            // 中止要在這裡自己認出來，不能指望下面那兩個呼叫替我們發現：
            // 工具把「被取消」當成一次失敗的呼叫回報給模型，不會往上丟；
            // 模型那側會不會察覺取消，則要看各家實作。
            // 喊停時佇列裡的訊息已經被丟掉，上面拿不到，所以先寫再檢查不會多寫。
            try Task.checkCancellation()
            let history = await conversations.history(chatID: chatID)
            log.request(step: step, historyCount: history.count)
            // 實測真正久的是等模型回應，所以每步送出請求時就更新
            await status.record(step: step)
            let started = ContinuousClock.now
            let request = ModelRequest(system: systemPrompt(), messages: history, tools: toolSpecs)
            guard
                let response = try await host.interruptible(
                    chatID: chatID, { [model] in try await model.complete(request) })
            else {
                // 被新訊息打斷：不回覆，也不收尾。上下文停在用戶訊息或工具結果上，
                // 形狀是合法的，帶著新訊息的那一輪會從這裡接著問
                return .interrupted
            }
            let calls = response.toolCalls
            stats.record(response.usage)
            // 耗時在收到回應時就量，不含後面寫 db 的時間
            let elapsed = ContinuousClock.now - started

            let reply = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // 沒工具可跑也沒話可說的回覆不留進對話，否則下一輪會送出空訊息被 API 拒絕
            let isEmpty = calls.isEmpty && reply.isEmpty
            if !isEmpty { try await conversations.append(response.message(from: model), chatID: chatID) }
            // 跟寫入有關的 log 一律在寫完 db 之後才印：看到這幾行，就代表這一步的回覆已經存好了。
            // 空回覆沒寫 db 也照樣記，才看得到模型這一步回了什麼
            log.response(step: step, elapsed: elapsed, usage: response.usage)
            for block in response.content {
                if case .reasoning(let reasoning) = block { log.reasoning(reasoning.text) }
            }
            guard !isEmpty else {
                try await channel.send(
                    chatID: chatID, text: "（模型沒有回覆內容，停止原因：\(response.rawStopReason ?? "未知")）")
                return .done
            }

            guard !calls.isEmpty else {
                // 講完話、沒有要用工具，這一輪就結束
                try await channel.send(chatID: chatID, text: reply)
                return .done
            }

            // 每個呼叫都要有對應的結果，API 才會接受下一次請求
            var results: [ToolResult] = []
            var endsTurn = false
            for call in calls {
                // 喊停之後同一步剩下的工具不能再跑：只有跑指令的工具會理會取消，
                // 讀寫檔的會照樣做完，等於用戶喊停了檔案還是被改。
                // 仍然要給一個結果，工具呼叫跟結果成對，上下文才合法。
                guard !Task.isCancelled else {
                    results.append(ToolResult(callID: call.id, content: Self.skippedNote, isError: true))
                    continue
                }
                results.append(await runTool(call, chatID: chatID, preamble: reply, log: log))
                if tools[call.name]?.endsTurn == true { endsTurn = true }
            }
            try await conversations.append(.toolResults(results), chatID: chatID)

            // 終止型工具（例如 ask）已經把球交還給用戶，繼續追問模型只會讓它自言自語。
            // 結果補完整才收工，下一則訊息才接得上。
            if endsTurn { return .done }
        }

        // 按鈕送出的就是「繼續」兩個字，等同用戶自己打，模型從上下文接著做
        try await channel.send(
            chatID: chatID, text: "已達單則訊息的步數上限（\(maxSteps)），先停在這裡。",
            buttons: [ChoiceButton(Self.continueWord)])
        return .limited
    }

    /// 中止後在上下文留一則系統備註，否則模型下一輪會若無其事接著做
    /// （照 TS 版的 `STOPPED_NOTE`）。
    ///
    /// 先修補上下文再寫備註：順序反過來的話，備註會併進半截的工具呼叫裡。
    func noteStopped(chatID: String) async {
        await conversations.repair(chatID: chatID)
        try? await conversations.append(.user(Self.stoppedNote), chatID: chatID)
    }

    /// 執行一個工具。失敗不中斷整輪：把錯誤訊息回給模型，讓它換個做法。
    /// preamble 是模型這一步講的話，工具要問用戶時會併在問題前面當前因後果。
    func runTool(
        _ call: ToolCall, chatID: String, preamble: String, log: TurnLog
    ) async -> ToolResult {
        guard let tool = tools[call.name] else {
            log.tool(name: call.name, summary: nil)
            return ToolResult(
                callID: call.id, content: ToolError.unknownTool(name: call.name).message, isError: true)
        }
        log.tool(name: call.name, summary: tool.summary(input: call.input))
        do {
            let output = try await tool.run(
                input: call.input, context: context(chatID: chatID, preamble: preamble))
            return ToolResult(callID: call.id, content: output.isEmpty ? "（沒有輸出）" : output)
        } catch {
            return ToolResult(callID: call.id, content: error.readableMessage, isError: true)
        }
    }

    /// 工具跑起來的環境。問用戶的能力從這裡給出去，工具本身不用認識通訊軟體。
    ///
    /// preamble（模型這一步講的話）和問題併成一則送：模型習慣把分析寫在文字裡、
    /// 只把問句放進工具參數，不帶上說明的話用戶只會看到一句沒頭沒尾的問題。
    /// 兩者本來就是模型同一次回應產生的，畫面上也就是一則，按鈕掛在最後。
    /// 太長的話通訊軟體自己會拆，按鈕仍然跟在結尾。
    func context(chatID: String, preamble: String = "") -> ToolContext {
        let channel = channel
        return ToolContext(chatID: chatID, logger: logger) { text, options in
            try await channel.send(
                chatID: chatID, text: Self.question(text, preamble: preamble),
                buttons: options.map(ChoiceButton.init))
        }
    }

    /// 說明在前、問句在後，中間空一行
    static func question(_ text: String, preamble: String) -> String {
        preamble.isEmpty ? text : preamble + "\n\n" + text
    }
}
