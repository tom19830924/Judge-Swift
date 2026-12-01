import Foundation
import Foundry

/// 對話迴圈：收到訊息 → 加進這個聊天室的歷史 → 問模型 → 模型要用工具就執行再問一次 → 回覆。
/// 還沒有持久化，重啟後對話從頭開始。
public actor Agent {
    let model: any ModelClient
    let channel: any Channel
    /// 每次推論都重讀，改完 IDENTITY.md 不用重啟
    let systemPrompt: @Sendable () -> String
    let logger: Logger
    /// 模型能用的工具，用名稱查
    let tools: [String: any Tool]
    let toolSpecs: [ToolSpec]
    /// 每個聊天室各自的對話歷史
    var histories: [String: [Message]] = [:]
    /// 每個聊天室最新排進去的工作，串起來確保同一個聊天室一次只處理一則訊息
    var queues: [String: Queued] = [:]
    var nextQueueId = 0
    /// 歷史最多留幾則，超過就丟掉最舊的（第一版的簡單防爆機制）
    let maxHistory: Int
    /// 一則訊息最多做幾輪推論，防止工具迴圈停不下來。建好就不會變，所以不需要隔離。
    nonisolated let maxSteps: Int
    /// 多久重送一次「正在輸入中」。Telegram 的效果只維持幾秒，所以要比那個短。
    let typingInterval: Duration

    /// 排隊中的處理工作。id 用來判斷佇列尾端是不是還是自己（Task 不是物件，不能比對身分）
    struct Queued {
        var id: Int
        var task: Task<Void, Never>
    }

    public init(
        model: any ModelClient,
        channel: any Channel,
        tools: [any Tool] = [],
        maxHistory: Int = 100,
        maxSteps: Int = Config.defaultMaxSteps,
        typingInterval: Duration = .seconds(4),
        logger: Logger = .standard,
        systemPrompt: @escaping @Sendable () -> String,
    ) {
        self.model = model
        self.channel = channel
        self.tools = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { _, last in last })
        self.toolSpecs = tools.map(\.spec)
        self.maxHistory = maxHistory
        self.maxSteps = maxSteps
        self.typingInterval = typingInterval
        self.logger = logger
        self.systemPrompt = systemPrompt
    }

    /// 收到訊息就排進該聊天室的佇列，馬上回來繼續收下一則
    public func handleMessage(_ incoming: IncomingMessage) {
        let previous = queues[incoming.chatID]?.task
        nextQueueId += 1
        let id = nextQueueId
        let task = Task { [weak self] in
            await previous?.value
            await self?.process(incoming)
            await self?.finishQueue(chatID: incoming.chatID, id: id)
        }
        queues[incoming.chatID] = Queued(id: id, task: task)
    }

    /// 等所有排隊中的訊息處理完（測試用）
    public func drain() async {
        while let queued = queues.values.first {
            await queued.task.value
        }
    }

    /// 佇列尾端還是自己時才清掉，不然會把後面排進來的工作弄丟
    func finishQueue(chatID: String, id: Int) {
        if queues[chatID]?.id == id { queues[chatID] = nil }
    }

    func process(_ incoming: IncomingMessage) async {
        let chatID = incoming.chatID
        let text = incoming.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/") {
            await runCommand(text, chatID: chatID)
            return
        }

        var history = histories[chatID] ?? []
        history.append(.user(text))
        let typing = startTyping(chatID: chatID)
        defer { typing.cancel() }

        let turnLog = TurnLog(logger: logger, chatID: chatID)
        var stats = TurnStats()
        let started = ContinuousClock.now
        turnLog.start()
        do {
            try await runTurn(chatID: chatID, history: &history, log: turnLog, stats: &stats)
            turnLog.finish(
                steps: stats.steps, elapsed: ContinuousClock.now - started, newTokens: stats.newTokens)
        } catch {
            // 這一輪失敗就整輪不留進歷史：半截的工具呼叫沒有對應結果，下次會被 API 拒絕
            turnLog.finish(
                steps: stats.steps, elapsed: ContinuousClock.now - started,
                error: error.readableMessage)
            try? await channel.send(chatID: chatID, text: "出錯了：\(error.readableMessage)")
        }
    }

    /// 一則用戶訊息的處理過程：問模型，模型要用工具就執行再問，直到它給出最終回覆。
    /// 中間的過程只留在歷史裡，只有最後的文字會送給用戶。
    func runTurn(
        chatID: String, history: inout [Message], log: TurnLog, stats: inout TurnStats
    ) async throws {
        for step in 1...max(maxSteps, 1) {
            log.request(step: step, historyCount: history.count)
            let started = ContinuousClock.now
            let response = try await model.complete(
                ModelRequest(system: systemPrompt(), messages: history, tools: toolSpecs))
            let calls = response.toolCalls
            stats.record(response.usage)
            log.response(step: step, elapsed: ContinuousClock.now - started, usage: response.usage)

            let reply = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !calls.isEmpty || !reply.isEmpty else {
                // 沒工具可跑也沒話可說。這種內容不留進歷史，否則下一輪會送出空訊息被 API 拒絕
                histories[chatID] = trimmed(history)
                try await channel.send(
                    chatID: chatID, text: "（模型沒有回覆內容，停止原因：\(response.rawStopReason ?? "未知")）")
                return
            }
            history.append(Message(role: .assistant, content: response.content))

            guard !calls.isEmpty else {
                // 講完話、沒有要用工具，這一輪就結束
                histories[chatID] = trimmed(history)
                try await channel.send(chatID: chatID, text: reply)
                return
            }

            // 每個呼叫都要有對應的結果，API 才會接受下一次請求
            var results: [ToolResult] = []
            var endsTurn = false
            for call in calls {
                results.append(await runTool(call, chatID: chatID, log: log))
                if tools[call.name]?.endsTurn == true { endsTurn = true }
            }
            history.append(.toolResults(results))

            // 終止型工具（例如 ask）已經把球交還給用戶，繼續追問模型只會讓它自言自語。
            // 結果補完整才收工，下一則訊息才接得上。
            if endsTurn {
                histories[chatID] = trimmed(history)
                return
            }
        }

        histories[chatID] = trimmed(history)
        try await channel.send(
            chatID: chatID, text: "已達單則訊息的步數上限（\(maxSteps)），先停在這裡。回覆「繼續」可以接著做。")
    }

    /// 執行一個工具。失敗不中斷整輪：把錯誤訊息回給模型，讓它換個做法。
    func runTool(_ call: ToolCall, chatID: String, log: TurnLog) async -> ToolResult {
        guard let tool = tools[call.name] else {
            log.tool(name: call.name, summary: nil)
            return ToolResult(
                callID: call.id, content: ToolError.unknownTool(name: call.name).message, isError: true)
        }
        log.tool(name: call.name, summary: tool.summary(input: call.input))
        do {
            let output = try await tool.run(input: call.input, context: context(chatID: chatID))
            return ToolResult(callID: call.id, content: output.isEmpty ? "（沒有輸出）" : output)
        } catch {
            return ToolResult(callID: call.id, content: error.readableMessage, isError: true)
        }
    }

    /// 工具跑起來的環境。問用戶的能力從這裡給出去，工具本身不用認識通訊軟體。
    nonisolated func context(chatID: String) -> ToolContext {
        let channel = channel
        return ToolContext(chatID: chatID, logger: logger) { text, options in
            try await channel.send(chatID: chatID, text: text, buttons: options.map(ChoiceButton.init))
        }
    }

    func runCommand(_ text: String, chatID: String) async {
        let name = text.split(separator: " ").first.map(String.init) ?? text
        switch name {
        case "/new":
            histories[chatID] = []
            try? await channel.send(chatID: chatID, text: "已開始新的一段對話。")
        case "/status":
            let count = histories[chatID]?.count ?? 0
            try? await channel.send(chatID: chatID, text: "模型：\(model.model)\n這段對話 \(count) 則訊息")
        default:
            try? await channel.send(chatID: chatID, text: "不認識的指令：\(name)")
        }
    }

    /// 推論期間持續顯示「正在輸入中」，效果只維持幾秒所以要定期重送
    func startTyping(chatID: String) -> Task<Void, Never> {
        let channel = channel
        let interval = typingInterval
        return Task {
            while !Task.isCancelled {
                try? await channel.typing(chatID: chatID)
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
    }

    /// 超過上限就丟掉最舊的。丟完開頭要是用戶自己打的訊息：
    /// 模型回覆和工具結果都不能當開頭（工具結果會找不到對應的呼叫，API 會拒絕）。
    func trimmed(_ history: [Message]) -> [Message] {
        guard history.count > maxHistory else { return history }
        var kept = Array(history.suffix(maxHistory))
        while let first = kept.first, !first.isUserText { kept.removeFirst() }
        return kept
    }
}
