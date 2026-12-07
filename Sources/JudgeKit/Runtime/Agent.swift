import Foundation
import Foundry

/// 對話迴圈：收到訊息 → 加進這個聊天室目前的對話 → 問模型 → 模型要用工具就執行再問一次 → 回覆。
///
/// 每個聊天室同時只有一段「進行中的對話」（session），訊息一進來就寫進資料庫，
/// 所以重啟後接得回來，程式當掉也只會掉最後沒跑完的那一步。
public actor Agent {
    let model: any ModelClient
    let channel: any Channel
    let store: SessionStore
    /// 每次推論都重讀，改完 IDENTITY.md 不用重啟
    let systemPrompt: @Sendable () -> String
    let logger: Logger
    /// 模型能用的工具，用名稱查
    let tools: [String: any Tool]
    let toolSpecs: [ToolSpec]
    /// 每個聊天室目前在哪一段對話。沒有就是下一則訊息要開新的一段。
    var sessions: [String: ActiveSession] = [:]
    /// 每個聊天室最新排進去的工作，串起來確保同一個聊天室一次只處理一則訊息
    var queues: [String: Queued] = [:]
    /// 每個聊天室「正在執行」的那一輪。``queues`` 存的是最新排進來的，可能還卡在
    /// `await previous` 等著輪到它；要中止的是正在跑的這個，兩者不是同一個。
    var running: [String: Running] = [:]
    /// 每個聊天室「這個編號以前排進來的訊息都不要做了」。
    /// 中止時連排隊中的一起丟掉：那些是用戶喊停之前講的話。
    var droppedBefore: [String: Int] = [:]
    /// 不排隊、收到就處理的工作（目前只有停止按鈕）。``drain()`` 也要等它們，
    /// 否則測試會在回應送出之前就結束。
    var urgent: [Int: Task<Void, Never>] = [:]
    /// 每個聊天室「現在還能併進去的那一批」的編號。
    /// 那一批開始處理、或是收到指令時就關掉，之後的訊息另外開一批。
    var openBatch: [String: Int] = [:]
    /// 每個聊天室正在等回應的那次模型請求。收到新訊息要中止它，
    /// 否則模型是在看不到那句話的情況下決定下一步，白跑一步。
    var thinking: [String: Task<ModelResponse, any Error>] = [:]
    /// 批次編號 → 還沒併進上下文的訊息。
    ///
    /// 排隊的那件工作和 ``takeWaiting(chatID:)`` 都看這裡，誰先拿到就由誰處理；
    /// 被拿走之後另一邊會看到空的，自動跳過，所以同一批話不會被講兩次。
    var pending: [Int: [String]] = [:]
    var nextQueueId = 0
    /// 一則訊息最多做幾輪推論，防止工具迴圈停不下來。建好就不會變，所以不需要隔離。
    nonisolated let maxSteps: Int
    /// 多久重送一次「正在輸入中」。Telegram 的效果只維持幾秒，所以要比那個短。
    let typingInterval: Duration
    /// 沒有新動作時，隔多久更新一次狀態訊息的經過時間。測試會調短。
    let statusTick: Duration

    /// 沒有新動作時，隔這麼久更新一次經過的時間，證明還活著
    public static let statusTick = Duration.seconds(60)

    /// /resume 一次列幾段。手機上一列一顆按鈕，太多會刷掉整個畫面。
    public static let resumeListSize = 10

    /// 撞到步數上限時，那顆按鈕送出的字。等同用戶自己打，所以不需要額外的指令。
    public static let continueWord = "繼續"

    /// 中止後寫進上下文的系統備註
    /// 喊停時還沒輪到的工具呼叫，用這句當結果
    static let skippedNote = "（已中止，沒有執行）"
    static let stoppedNote =
        "[系統備註] 上一輪處理被用戶按停止中止，沒有做完。除非用戶要求，不要接著做；"
        + "也不要回應或複述這則備註，直接處理用戶接下來的訊息。"

    /// 進行中的一段對話：基本資料加上送給模型的完整上下文
    struct ActiveSession {
        var info: SessionInfo
        var history: [Message]
    }

    /// 排隊中的處理工作。id 用來判斷佇列尾端是不是還是自己（Task 不是物件，不能比對身分）
    struct Queued {
        var id: Int
        var task: Task<Void, Never>
    }

    /// 正在執行的一輪：取消用的 task，加上那一輪的狀態訊息。
    ///
    /// 狀態訊息要一起記著，因為收尾必須由 ``stopNow(chatID:)`` 那一側做——
    /// 被取消的 task 自己已經送不出任何訊息了。
    struct Running {
        var task: Task<Void, Never>
        var status: TurnStatus
    }

    public init(
        model: any ModelClient,
        channel: any Channel,
        store: SessionStore,
        tools: [any Tool] = [],
        maxSteps: Int = Config.defaultMaxSteps,
        typingInterval: Duration = .seconds(4),
        statusTick: Duration = Agent.statusTick,
        logger: Logger = .standard,
        systemPrompt: @escaping @Sendable () -> String,
    ) {
        self.model = model
        self.channel = channel
        self.store = store
        self.tools = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { _, last in last })
        self.toolSpecs = tools.map(\.spec)
        self.maxSteps = maxSteps
        self.typingInterval = typingInterval
        self.statusTick = statusTick
        self.logger = logger
        self.systemPrompt = systemPrompt
    }

    /// 收到訊息就排進該聊天室的佇列，馬上回來繼續收下一則
    public func handleMessage(_ incoming: IncomingMessage) {
        nextQueueId += 1
        let id = nextQueueId
        // 中止一定要在進佇列之前攔下來：排進去的話得等那一輪跑完才輪到它，
        // 等於在事情做完之後才被聽到，跟沒有這個按鈕一樣
        guard incoming.control != .stop else {
            urgent[id] = Task { [weak self] in
                await self?.stopNow(chatID: incoming.chatID)
                await self?.finishUrgent(id: id)
            }
            return
        }
        let chatID = incoming.chatID
        let text = incoming.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/") {
            // 指令之後來的文字要排在指令後面，不能併進指令之前的那一批
            openBatch[chatID] = nil
            enqueue(chatID: chatID, id: id) { await $0.runCommand(text, chatID: chatID) }
            return
        }
        // 模型還在想的話就中止它：這一輪已經問出去的東西看不到這句話，
        // 讓它作廢，由帶著新訊息的那一輪重新問一次，用戶只會收到一次回覆
        let wasThinking = thinking[chatID] != nil
        thinking[chatID]?.cancel()
        // 已經有一批在等就併進去：連打的訊息一起推論、只回一次，
        // 而且正在跑的那一輪會在下一步開頭把它們接走
        if let open = openBatch[chatID] {
            pending[open, default: []].append(text)
        } else {
            openBatch[chatID] = id
            pending[id] = [text]
            enqueue(chatID: chatID, id: id) { await $0.processBatch(chatID: chatID, batchID: id) }
        }
        // 工具正在跑的話，這句要等它跑完才會被看到，可能要好一陣子，
        // 先在狀態訊息上回報收到了。中止重問的那條路不用：馬上就會重新推論。
        if !wasThinking, let status = running[chatID]?.status {
            Task { await status.refreshNow() }
        }
    }

    /// 還在等著併進這一輪的插話有幾則，狀態訊息用來回報「收到了」
    func waitingCount(chatID: String) -> Int {
        openBatch[chatID].flatMap { pending[$0]?.count } ?? 0
    }

    /// 排進該聊天室的佇列，接在前一件工作後面
    func enqueue(chatID: String, id: Int, work: @escaping @Sendable (Agent) async -> Void) {
        let previous = queues[chatID]?.task
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await work(self)
            await finishQueue(chatID: chatID, id: id)
        }
        queues[chatID] = Queued(id: id, task: task)
    }

    /// 等所有排隊中的訊息處理完（測試用）
    public func drain() async {
        while true {
            if let queued = queues.values.first {
                await queued.task.value
                continue
            }
            if let task = urgent.values.first {
                await task.value
                continue
            }
            return
        }
    }

    /// 啟動時接回每個聊天室最近活動的那段對話，並告訴用戶接的是哪一段。
    ///
    /// 不另外記「剛剛在哪一段」：剛打完 /new 還沒傳訊息就重啟的話，會接回 /new 之前那段。
    public func restoreAll() async {
        let chatIDs: [String]
        do {
            chatIDs = try await store.chatIDs()
        } catch {
            logger.log("讀不到舊的對話：\(error.readableMessage)")
            return
        }
        for chatID in chatIDs {
            guard let latest = try? await store.recentSessions(chatID: chatID, limit: 1).first,
                let session = try? await load(latest)
            else { continue }
            sessions[chatID] = session
            logger.log(tag: chatID, "啟動接回：\(latest.title)（\(session.history.count) 則）")
            try? await channel.send(
                chatID: chatID, text: "🔄 已重新啟動，接續上次的對話。\n\(describe(session))")
        }
    }

    /// 佇列尾端還是自己時才清掉，不然會把後面排進來的工作弄丟
    func finishQueue(chatID: String, id: Int) {
        if queues[chatID]?.id == id { queues[chatID] = nil }
    }

    func finishUrgent(id: Int) {
        urgent[id] = nil
    }

    func processBatch(chatID: String, batchID: Int) async {
        // 用戶已經喊停了，這批是喊停之前排進來的，做了也不是他現在要的
        guard batchID > droppedBefore[chatID] ?? 0 else {
            logger.log(tag: chatID, "已中止，跳過排隊中的訊息")
            return
        }
        // 開始處理了，之後進來的訊息要另外開一批
        if openBatch[chatID] == batchID { openBatch[chatID] = nil }
        let texts = pending.removeValue(forKey: batchID) ?? []
        // 空的代表上一輪已經在某一步把這批話接走了，這裡就沒事做
        guard !texts.isEmpty else { return }

        let started = ContinuousClock.now
        let status = TurnStatus(
            channel: channel, chatID: chatID, started: started,
            tick: statusTick, logger: logger,
            waiting: { [weak self] in await self?.waitingCount(chatID: chatID) ?? 0 })
        // 推論本體放進一個可以取消的 Task，停止按鈕取消的就是它。
        // 不能直接取消佇列裡那個：那個存的是最新排進來的，不是正在跑的這個。
        let work = Task { [weak self] in
            guard let self else { return }
            await runMessage(chatID: chatID, texts: texts, status: status, started: started)
        }
        running[chatID] = Running(task: work, status: status)
        await work.value
        running[chatID] = nil
    }

    /// 真正處理一批用戶訊息。被 ``processBatch(chatID:batchID:)`` 包在可取消的 Task 裡跑。
    func runMessage(
        chatID: String, texts: [String], status: TurnStatus, started: ContinuousClock.Instant
    ) async {
        let typing = startTyping(chatID: chatID)
        defer { typing.cancel() }

        let turnLog = TurnLog(logger: logger, chatID: chatID)
        var stats = TurnStats()
        await status.start()
        turnLog.start()
        do {
            try await startSessionIfNeeded(chatID: chatID, firstText: texts.first ?? "")
            // 連續的用戶訊息在上下文裡會併成一則（``append(_:chatID:usage:)``）
            for text in texts { try await append(.user(text), chatID: chatID) }
            let outcome = try await runTurn(
                chatID: chatID, log: turnLog, status: status, stats: &stats)
            await status.finish(outcome)
            turnLog.finish(
                steps: stats.steps, elapsed: ContinuousClock.now - started, newTokens: stats.newTokens)
        } catch {
            // 已經寫進資料庫的部分留著，但記憶體裡的上下文可能停在半截的工具呼叫上，
            // 補成「中斷」才不會讓下一則訊息被 API 拒絕
            repairHistory(chatID: chatID)
            // 被中止不是出錯。狀態訊息和給用戶的回報都由 stopNow 那側做：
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
            try? await channel.send(chatID: chatID, text: "出錯了：\(error.readableMessage)")
        }
    }

    /// 中止目前這一輪，並把排隊中的訊息一起丟掉。
    ///
    /// 不排隊、收到就處理（攔截在 ``handleMessage(_:)``）。取消會一路傳到模型請求和
    /// 正在跑的指令：指令那側會對整個程序群組送訊號，連它開出來的子孫一起停。
    func stopNow(chatID: String) async {
        // 喊停之前排進來的都不做了。沒有正在跑的那一輪時也要設，
        // 否則排隊中的訊息會在「現在沒有正在處理的工作」之後接著跑起來
        droppedBefore[chatID] = nextQueueId
        guard let running = running[chatID] else {
            try? await channel.send(chatID: chatID, text: "現在沒有正在處理的工作。")
            return
        }
        running.task.cancel()
        // 不等它收完尾：取消要立刻回報，用戶才知道喊停有被聽到
        await running.status.finish(.cancelled)
        try? await channel.send(chatID: chatID, text: "⏹ 已中止。")
    }

    /// 把排隊中的訊息併進目前的上下文，不用等這一輪做完。
    ///
    /// 留下一個空的批次而不是整個刪掉：排在佇列裡的那件工作會看到空的就跳過，
    /// 這批話才不會被處理第二次。
    func takeWaiting(chatID: String) async throws {
        guard let open = openBatch[chatID], let texts = pending[open], !texts.isEmpty else { return }
        pending[open] = []
        openBatch[chatID] = nil
        for text in texts { try await append(.user(text), chatID: chatID) }
        logger.log(tag: chatID, "把 \(texts.count) 則新訊息併進這一輪")
    }

    /// 中止後在上下文留一則系統備註，否則模型下一輪會若無其事接著做
    /// （照 TS 版的 `STOPPED_NOTE`）。
    ///
    /// 先修補上下文再寫備註：順序反過來的話，備註會併進半截的工具呼叫裡。
    func noteStopped(chatID: String) async {
        repairHistory(chatID: chatID)
        try? await append(.user(Self.stoppedNote), chatID: chatID)
    }

    /// 把目前的上下文修成 API 接受的形狀。跟重啟後讀回來時做的是同一件事。
    func repairHistory(chatID: String) {
        guard var session = sessions[chatID] else { return }
        session.history = SessionStore.repaired(session.history)
        sessions[chatID] = session
    }

    /// 一則用戶訊息的處理過程：問模型，模型要用工具就執行再問，直到它給出最終回覆。
    /// 中間的過程只留在對話紀錄裡，只有最後的文字會送給用戶。
    /// 回傳怎麼收尾的，狀態訊息才能把「做完了」和「步數用完了」分開講。
    func runTurn(
        chatID: String, log: TurnLog, status: TurnStatus, stats: inout TurnStats
    ) async throws -> TurnStatus.Outcome {
        for step in 1...max(maxSteps, 1) {
            // 中止要在這裡自己認出來，不能指望下面那兩個呼叫替我們發現：
            // 工具把「被取消」當成一次失敗的呼叫回報給模型，不會往上丟；
            // 模型那側會不會察覺取消，則要看各家實作。
            try Task.checkCancellation()
            // 工具執行期間傳來的訊息，在下一次請求之前併進來，不用等這一輪做完。
            // 放在這裡是因為此刻上下文一定是完整的：上一步的工具結果已經寫回去了，
            // 不會把用戶的話插在半截的工具呼叫中間（那樣 API 會拒絕）。
            if step > 1 { try await takeWaiting(chatID: chatID) }
            let history = sessions[chatID]?.history ?? []
            log.request(step: step, historyCount: history.count)
            // 實測真正久的是等模型回應，所以每步送出請求時就更新
            await status.record(step: step)
            let started = ContinuousClock.now
            guard
                let response = try await think(
                    chatID: chatID,
                    request: ModelRequest(
                        system: systemPrompt(), messages: history, tools: toolSpecs))
            else {
                // 被新訊息打斷：不回覆，也不收尾。上下文停在用戶訊息或工具結果上，
                // 形狀是合法的，帶著新訊息的那一輪會從這裡接著問
                return .interrupted
            }
            let calls = response.toolCalls
            stats.record(response.usage)
            log.response(step: step, elapsed: ContinuousClock.now - started, usage: response.usage)

            let reply = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !calls.isEmpty || !reply.isEmpty else {
                // 沒工具可跑也沒話可說。這種內容不留進對話，否則下一輪會送出空訊息被 API 拒絕
                try await channel.send(
                    chatID: chatID, text: "（模型沒有回覆內容，停止原因：\(response.rawStopReason ?? "未知")）")
                return .done
            }
            try await append(
                Message(role: .assistant, content: response.content), chatID: chatID,
                usage: response.usage)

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
            try await append(.toolResults(results), chatID: chatID)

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

    /// 問模型。期間收到新訊息會中止這次請求並回傳 nil，呼叫端要放棄這一輪。
    ///
    /// 要跟停止按鈕分開：停止取消的是外層那個 Task，這裡要往上丟；
    /// 新訊息只中止 ``thinking`` 裡這一個請求，外層沒有被取消，所以回 nil。
    func think(chatID: String, request: ModelRequest) async throws -> ModelResponse? {
        let task = Task { try await model.complete(request) }
        thinking[chatID] = task
        defer { thinking[chatID] = nil }
        do {
            // 外層被停止按鈕取消時，這個子 Task 不會自動跟著取消（它不是結構化的子任務），
            // 所以要自己轉手下去
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch is CancellationError {
            try Task.checkCancellation()
            return nil
        }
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
    nonisolated func context(chatID: String, preamble: String = "") -> ToolContext {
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

    // MARK: - 對話

    /// 收到第一則訊息才開新的一段，空的對話不會留在清單裡
    func startSessionIfNeeded(chatID: String, firstText: String) async throws {
        guard sessions[chatID] == nil else { return }
        let info = try await store.createSession(
            chatID: chatID, title: SessionTitle.from(firstText), model: model.model)
        sessions[chatID] = ActiveSession(info: info, history: [])
    }

    /// 寫進資料庫，同時加進記憶體裡的上下文。
    ///
    /// 上一則已經是用戶訊息時（例如上一輪出錯停住），上下文裡要合併成一則，
    /// 維持用戶與模型交替，否則 API 會拒絕。資料庫照樣分開存，讀回來時再合併。
    func append(_ message: Message, chatID: String, usage: Usage? = nil) async throws {
        guard var session = sessions[chatID] else { return }
        if message.role == .user, session.history.last?.role == .user {
            session.history[session.history.count - 1].content += message.content
        } else {
            session.history.append(message)
        }
        session.info.messageCount += 1
        if let usage { session.info.lastInputTokens = usage.inputTokens }
        sessions[chatID] = session
        try await store.append(
            message, to: session.info.id, model: model.model, inputTokens: usage?.inputTokens)
    }

    /// 從資料庫讀回一段對話的內容
    func load(_ info: SessionInfo) async throws -> ActiveSession {
        ActiveSession(info: info, history: try await store.messages(of: info.id))
    }

    /// 回報目前在哪一段、有多少內容
    func describe(_ session: ActiveSession) -> String {
        "「\(session.info.title)」（\(session.history.count) 則訊息）"
    }

    // MARK: - 指令

    /// 這個代理人支援的指令，啟動時註冊成通訊軟體的指令選單。
    ///
    /// 這是唯一的事實來源：``runCommand(_:chatID:)`` 的分支要跟這份清單一致，
    /// 有測試會檢查。加指令時兩邊一起改。
    ///
    /// 沒有「停止」：中止是狀態訊息上的按鈕（``ControlAction/stop``），不是要打出來的指令。
    public static let commands: [Command] = [
        Command(name: "new", description: "開新的對話"),
        Command(name: "resume", description: "恢復之前的對話"),
        Command(name: "rename", description: "幫目前的對話取名稱，不帶名稱就由模型取"),
        Command(name: "status", description: "看目前的模型和對話"),
    ]

    func runCommand(_ text: String, chatID: String) async {
        let parts = text.split(separator: " ", maxSplits: 1)
        let name = parts.first.map(String.init) ?? text
        let argument = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        switch name {
        case "/new":
            sessions[chatID] = nil
            try? await channel.send(chatID: chatID, text: "✨ 已開新的對話。之前的對話都還在，打 /resume 可以切回去。")
        case "/resume":
            await resume(chatID: chatID, argument: argument)
        case "/rename":
            await rename(chatID: chatID, argument: argument)
        case "/status":
            await showStatus(chatID: chatID)
        default:
            try? await channel.send(chatID: chatID, text: "不認識的指令：\(name)")
        }
    }

    func showStatus(chatID: String) async {
        var lines = ["模型：\(model.model)"]
        if let session = sessions[chatID] {
            lines.append("目前這段：\(describe(session))")
            if let tokens = session.info.lastInputTokens {
                lines.append("上次送出：約 \(tokens) token")
            }
        } else {
            lines.append("目前這段：還沒開始（下一則訊息會開新的一段）")
        }
        try? await channel.send(chatID: chatID, text: lines.joined(separator: "\n"))
    }

    /// 沒帶參數就列出最近的對話讓用戶選，帶編號就直接切過去
    func resume(chatID: String, argument: String) async {
        let recent: [SessionInfo]
        do {
            recent = try await store.recentSessions(chatID: chatID, limit: Self.resumeListSize)
        } catch {
            try? await channel.send(chatID: chatID, text: "讀不到舊的對話：\(error.readableMessage)")
            return
        }
        guard !recent.isEmpty else {
            try? await channel.send(chatID: chatID, text: "還沒有可以恢復的對話。")
            return
        }
        guard !argument.isEmpty else {
            await showResumeList(chatID: chatID, recent: recent)
            return
        }
        // 編號對應的是「現在」這份清單，跟 /resume 列出來的順序一樣
        guard let number = Int(argument), recent.indices.contains(number - 1) else {
            try? await channel.send(chatID: chatID, text: "沒有編號 \(argument) 的對話。打 /resume 看清單。")
            return
        }
        await switchTo(recent[number - 1], chatID: chatID)
    }

    /// 按鈕顯示完整標籤，按下去送出的是 `/resume 編號`：callback_data 只有 64 bytes，塞不下標題
    func showResumeList(chatID: String, recent: [SessionInfo]) async {
        let currentID = sessions[chatID]?.info.id
        let buttons = recent.enumerated().map { index, info in
            ChoiceButton(
                label: "\(info.id == currentID ? "▶ " : "")\(info.title)・\(Self.timeText(info.updatedAt))",
                payload: "/resume \(index + 1)")
        }
        // 這段文字刻意寫長：桌面版 Telegram 會把按鈕壓縮成訊息文字的寬度，
        // 文字比最長的按鈕短時，按鈕就會被從中間省略。順便把 ▶ 的意思講清楚。
        try? await channel.send(
            chatID: chatID,
            text: "選擇要恢復的對話。▶ 是目前這段，按下其他選項就會切換過去，舊的內容都還在。",
            buttons: buttons)
    }

    func switchTo(_ info: SessionInfo, chatID: String) async {
        guard sessions[chatID]?.info.id != info.id else {
            try? await channel.send(chatID: chatID, text: "已經在這段了：\(info.title)")
            return
        }
        do {
            let session = try await load(info)
            sessions[chatID] = session
            try? await channel.send(chatID: chatID, text: "已切換到：\(describe(session))")
        } catch {
            try? await channel.send(chatID: chatID, text: "讀不到這段對話：\(error.readableMessage)")
        }
    }

    /// 幫目前這段對話改名。帶名稱就直接用，不帶就請模型取。
    ///
    /// 請模型那次是獨立於對話之外的一次性請求，問答都不寫進對話紀錄，
    /// 所以之後的每一輪推論看不到它（理由見 ``SessionTitle/request(for:)``）。
    func rename(chatID: String, argument: String) async {
        guard let session = sessions[chatID], !session.history.isEmpty else {
            try? await channel.send(chatID: chatID, text: "目前沒有對話內容，無法命名。")
            return
        }

        var title = SessionTitle.from(argument)
        if argument.isEmpty {
            let typing = startTyping(chatID: chatID)
            defer { typing.cancel() }
            do {
                let response = try await model.complete(SessionTitle.request(for: session.history))
                title = SessionTitle.cleaned(response.text)
            } catch {
                try? await channel.send(chatID: chatID, text: "取名失敗：\(error.readableMessage)")
                return
            }
            guard !title.isEmpty else {
                try? await channel.send(chatID: chatID, text: "模型沒有給出名稱，再試一次，或打 /rename 名稱 自己指定。")
                return
            }
        }

        do {
            try await store.rename(sessionID: session.info.id, title: title)
        } catch {
            try? await channel.send(chatID: chatID, text: "改名失敗：\(error.readableMessage)")
            return
        }
        sessions[chatID]?.info.title = title
        try? await channel.send(chatID: chatID, text: "已命名為：\(title)")
    }

    /// 清單上的時間：今天顯示時刻，其他交給系統講「多久以前」。
    ///
    /// 挑對話時要的是「多久以前」而不是確切日期，寫短也是為了按鈕：
    /// 標籤太長時 Telegram 會從中間省略，先被吃掉的正好是標題。
    /// 單位由 ``RelativeDateTimeFormatter`` 自己換（6 天內講天、再來講週、月、年），
    /// 所以這裡不需要自己分級。
    ///
    /// 語系寫死繁中，跟其他訊息一致：這支程式的輸出本來就都是中文，
    /// 不該因為跑在哪台機器上就變成英文。
    ///
    /// `now` 和 `calendar` 有預設值，正式呼叫不用傳；測試傳固定值才跑得穩。
    static func timeText(
        _ date: Date, now: Date = Date(), calendar: Calendar = .current
    ) -> String {
        guard !calendar.isDate(date, inSameDayAs: now) else {
            // 用 24 小時制：中文語系的 .hour() 會帶出「上午 / 下午」，白白佔掉按鈕三個字
            return date.formatted(
                .verbatim(
                    "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                    timeZone: calendar.timeZone, calendar: calendar))
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh-Hant-TW")
        formatter.calendar = calendar
        // 兩邊都對齊到當天零點，講的才是「差幾個日曆日」。直接丟原始時間的話，
        // 昨晚 23:50 在今天下午看會變成「14小時前」，剛過午夜看更會變成「40分鐘前」。
        return formatter.localizedString(
            for: calendar.startOfDay(for: date), relativeTo: calendar.startOfDay(for: now))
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
}
