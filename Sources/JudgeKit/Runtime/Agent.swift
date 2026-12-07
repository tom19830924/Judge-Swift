import Foundation
import Foundry

/// 對話迴圈：收到訊息 → 加進這個聊天室目前的對話 → 問模型 → 模型要用工具就執行再問一次 → 回覆。
///
/// 每個聊天室同時只有一段「進行中的對話」（session），訊息一進來就寫進資料庫，
/// 所以重啟後接得回來，程式當掉也只會掉最後沒跑完的那一步。
public actor Agent: TurnHost {
    let model: any ModelClient
    let channel: any Channel
    let conversations: Conversations
    let runner: TurnRunner
    let logger: Logger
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
    let typing: TypingIndicator
    /// 沒有新動作時，隔多久更新一次狀態訊息的經過時間。測試會調短。
    let statusTick: Duration

    /// 沒有新動作時，隔這麼久更新一次經過的時間，證明還活著
    public static let statusTick = Duration.seconds(60)

    /// 一則訊息最多做幾步推論。建好就不會變，所以不需要隔離。
    nonisolated var maxSteps: Int { runner.maxSteps }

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
        let conversations = Conversations(store: store, model: model.model)
        let typing = TypingIndicator(channel: channel, interval: typingInterval)
        self.model = model
        self.channel = channel
        self.conversations = conversations
        self.typing = typing
        self.runner = TurnRunner(
            model: model, channel: channel, conversations: conversations, tools: tools,
            systemPrompt: systemPrompt, maxSteps: maxSteps, typing: typing, logger: logger)
        self.statusTick = statusTick
        self.logger = logger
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
        if let command = incoming.command {
            // 指令之後來的文字要排在指令後面，不能併進指令之前的那一批
            openBatch[chatID] = nil
            enqueue(chatID: chatID, id: id) { await $0.runCommand(command, chatID: chatID) }
            return
        }
        let text = incoming.text.trimmingCharacters(in: .whitespacesAndNewlines)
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
        let restored: [ActiveSession]
        do {
            restored = try await conversations.restoreAll()
        } catch {
            logger.log("讀不到舊的對話：\(error.readableMessage)")
            return
        }
        for session in restored {
            let chatID = session.info.chatID
            logger.log(tag: chatID, "啟動接回：\(session.info.title)（\(session.history.count) 則）")
            try? await channel.send(
                chatID: chatID, text: "🔄 已重新啟動，接續上次的對話。\n\(session.label)")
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
            await runner.run(
                chatID: chatID, texts: texts, status: status, started: started, host: self)
        }
        running[chatID] = Running(task: work, status: status)
        await work.value
        running[chatID] = nil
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

    // MARK: - TurnHost

    /// 把排隊中的訊息交給正在跑的這一輪，不用等這一輪做完。
    ///
    /// 留下一個空的批次而不是整個刪掉：排在佇列裡的那件工作會看到空的就跳過，
    /// 這批話才不會被處理第二次。
    func takeWaiting(chatID: String) -> [String] {
        guard let open = openBatch[chatID], let texts = pending[open], !texts.isEmpty else { return [] }
        pending[open] = []
        openBatch[chatID] = nil
        return texts
    }

    /// 期間收到新訊息會中止這次請求並回傳 nil（見 ``handleMessage(_:)``）。
    ///
    /// 要跟停止按鈕分開：停止取消的是外層那個 Task，這裡要往上丟；
    /// 新訊息只中止 ``thinking`` 裡這一個請求，外層沒有被取消，所以回 nil。
    /// 登記和建立請求在同一段隔離區裡完成，中間不會漏接新訊息。
    func interruptible(
        chatID: String, _ request: @escaping @Sendable () async throws -> ModelResponse
    ) async throws -> ModelResponse? {
        let task = Task { try await request() }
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

    // MARK: - 指令

    /// 這個代理人支援的指令，啟動時註冊成通訊軟體的指令選單
    public static let commands: [Command] = CommandRouter.standard.menu

    func runCommand(_ command: CommandInvocation, chatID: String) async {
        await CommandRouter.standard.run(
            command,
            context: CommandContext(
                chatID: chatID, conversations: conversations, channel: channel, model: model,
                typing: typing))
    }
}
