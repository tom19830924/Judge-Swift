import Foundation
import Foundry

/// 代理人：收下每一則訊息，決定它要排隊、併進正在等的那一批，還是立刻中止目前這一輪。
///
/// 真正的工作交給別人：一輪推論是 ``TurnRunner``，指令是 ``CommandRouter``，
/// 對話的狀態和存取是 ``Conversations``。這裡只管「什麼時候、以什麼順序做」：
/// 同一個聊天室一次只處理一件（``ChatQueue``），連打的訊息併成一批（``Inbox``），
/// 推論期間的插話和停止按鈕要怎麼影響正在跑的那一輪。
///
/// 收訊息的決定都在 actor 裡同步做完，中間沒有 `await`：
/// 否則兩則連打的訊息可能被拆成兩批，或是排隊的順序跟收到的順序對不上。
public actor Agent: TurnHost {
    /// 每個聊天室目前用哪個服務商。一輪開始時才讀，`/providers` 換掉後下一輪生效
    let models: ModelSelection
    let channel: any Channel
    let conversations: Conversations
    let runner: TurnRunner
    let typing: TypingIndicator
    let logger: Logger
    /// 讀寫 config.json（`/models` 換模型用）。測試多半是 nil
    let settings: AgentSettings?
    /// 指令開的選單的狀態
    let menus = MenuStates()
    /// 沒有新動作時，隔多久更新一次狀態訊息的經過時間。測試會調短。
    let statusTick: Duration

    var queue = ChatQueue()
    var inbox = Inbox()
    /// 每個聊天室「正在執行」的那一輪。佇列記的是最新排進來的，可能還在等前一件做完；
    /// 要中止的是正在跑的這個，兩者不是同一個。
    var running: [String: Running] = [:]
    /// 每個聊天室正在等回應的那次模型請求。收到新訊息要中止它，
    /// 否則模型是在看不到那句話的情況下決定下一步，白跑一步。
    var thinking: [String: Task<ModelResponse, any Error>] = [:]
    /// 每則收到的訊息都拿一個編號，排隊和丟棄都靠它判斷先後
    var lastID = 0
    /// 每個聊天室正在等用戶打字回答的指令（例如 `/providers` 新增服務商在等網址和 key）。
    /// 有的話，用戶打的字交給那個指令，不送給模型；下了任何指令就不再等
    var awaitingInput: [String: String] = [:]

    /// 沒有新動作時，隔這麼久更新一次經過的時間，證明還活著
    public static let statusTick = Duration.seconds(60)

    /// 這個代理人支援的指令，啟動時註冊成通訊軟體的指令選單
    public static let commands: [Command] = CommandRouter.standard.menu

    /// 一則訊息最多做幾步推論。建好就不會變，所以不需要隔離。
    nonisolated var maxSteps: Int { runner.maxSteps }

    /// 正在執行的一輪：取消用的 task，加上那一輪的狀態訊息。
    ///
    /// 狀態訊息要一起記著，因為收尾必須由 ``stopNow(chatID:)`` 那一側做——
    /// 被取消的 task 自己已經送不出任何訊息了。
    struct Running {
        var task: Task<Void, Never>
        var status: TurnStatus
    }

    public init(
        models: ModelSelection,
        channel: any Channel,
        store: SessionStore,
        tools: [any Tool] = [],
        maxSteps: Int = Config.defaultMaxSteps,
        typingInterval: Duration = .seconds(4),
        statusTick: Duration = Agent.statusTick,
        logger: Logger = .standard,
        settings: AgentSettings? = nil,
        systemPrompt: @escaping @Sendable () -> String,
    ) {
        let conversations = Conversations(store: store)
        let typing = TypingIndicator(channel: channel, interval: typingInterval)
        self.models = models
        self.channel = channel
        self.conversations = conversations
        self.typing = typing
        self.runner = TurnRunner(
            models: models, channel: channel, conversations: conversations, tools: tools,
            systemPrompt: systemPrompt, maxSteps: maxSteps, typing: typing, logger: logger)
        self.statusTick = statusTick
        self.logger = logger
        self.settings = settings
    }

    /// 只有一個模型的代理人（測試用得最多）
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
        self.init(
            models: ModelSelection(catalog: ModelCatalog(single: model)), channel: channel, store: store,
            tools: tools, maxSteps: maxSteps, typingInterval: typingInterval, statusTick: statusTick,
            logger: logger, systemPrompt: systemPrompt)
    }

    // MARK: - 收訊息

    /// 收到訊息就排進該聊天室的佇列，馬上回來繼續收下一則
    public func handleMessage(_ incoming: IncomingMessage) {
        lastID += 1
        let id = lastID
        let chatID = incoming.chatID
        // 中止一定要在進佇列之前攔下來：排進去的話得等那一輪跑完才輪到它，
        // 等於在事情做完之後才被聽到，跟沒有這個按鈕一樣
        guard incoming.control != .stop else {
            queue.addUrgent(
                Task { [weak self] in
                    await self?.stopNow(chatID: chatID)
                    await self?.finishUrgent(id: id)
                }, id: id)
            return
        }
        // 選單按鈕：交給開這份選單的指令。跟指令一樣排進佇列，不會在模型跑到一半時改掉設定
        if let press = incoming.menu {
            inbox.close(chatID: chatID)
            enqueue(chatID: chatID, id: id) { await $0.runMenu(press, chatID: chatID) }
            return
        }
        if let command = incoming.command {
            // 下了指令就不再等之前那個指令的回答（這個指令自己要的話會再登記一次）
            awaitingInput[chatID] = nil
            // 指令之後來的文字要排在指令後面，不能併進指令之前的那一批
            inbox.close(chatID: chatID)
            enqueue(chatID: chatID, id: id) { await $0.runCommand(command, chatID: chatID) }
            return
        }
        // 有指令在等用戶回答：這句交給它，不送給模型
        if awaitingInput[chatID] != nil {
            inbox.close(chatID: chatID)
            enqueue(chatID: chatID, id: id) { await $0.runInput(incoming, chatID: chatID) }
            return
        }
        let text = incoming.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 模型還在想的話就中止它：這一輪已經問出去的東西看不到這句話，
        // 讓它作廢，由帶著新訊息的那一輪重新問一次，用戶只會收到一次回覆
        let wasThinking = thinking[chatID] != nil
        thinking[chatID]?.cancel()
        // 已經有一批在等就併進去：連打的訊息一起推論、只回一次，
        // 而且正在跑的那一輪會在下一步開頭把它們接走
        if inbox.add(text, chatID: chatID, id: id) {
            enqueue(chatID: chatID, id: id) { await $0.processBatch(chatID: chatID, batchID: id) }
        }
        // 工具正在跑的話，這句要等它跑完才會被看到，可能要好一陣子，
        // 先在狀態訊息上回報收到了。中止重問的那條路不用：馬上就會重新推論。
        if !wasThinking, let status = running[chatID]?.status {
            Task { await status.refreshNow() }
        }
    }

    /// 等所有排隊中的訊息處理完（測試用）
    public func drain() async {
        while let task = queue.next {
            await task.value
        }
    }

    /// 啟動時接回每個聊天室最近活動的那段對話，並告訴用戶接的是哪一段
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
            // 服務商接回這段對話最後用的那家
            await models.follow(session.history, chatID: chatID)
            let current = await models.current(chatID: chatID).label
            logger.log(tag: chatID, "啟動接回：\(session.info.title)（\(session.history.count) 則），用 \(current)")
            try? await channel.send(
                chatID: chatID, text: "🔄 已重新啟動，接續上次的對話。\n\(session.label)\n服務商：\(current)")
        }
    }

    // MARK: - 排隊

    /// 排進該聊天室的佇列，接在前一件工作後面
    func enqueue(chatID: String, id: Int, work: @escaping @Sendable (Agent) async -> Void) {
        let previous = queue.last(chatID: chatID)
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await work(self)
            await finishQueued(chatID: chatID, id: id)
        }
        queue.append(task, chatID: chatID, id: id)
    }

    func finishQueued(chatID: String, id: Int) {
        queue.finish(chatID: chatID, id: id)
    }

    func finishUrgent(id: Int) {
        queue.finishUrgent(id: id)
    }

    /// 輪到這一批了：拿走它的訊息，跑一輪推論
    func processBatch(chatID: String, batchID: Int) async {
        // 用戶已經喊停了，這批是喊停之前排進來的，做了也不是他現在要的
        guard !inbox.isDropped(batch: batchID, chatID: chatID) else {
            inbox.discard(batch: batchID)
            logger.log(tag: chatID, "已中止，跳過排隊中的訊息")
            return
        }
        let texts = inbox.take(batch: batchID, chatID: chatID)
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

    /// 還在等著併進這一輪的插話有幾則，狀態訊息用來回報「收到了」
    func waitingCount(chatID: String) -> Int {
        inbox.waitingCount(chatID: chatID)
    }

    func runCommand(_ command: CommandInvocation, chatID: String) async {
        await CommandRouter.standard.run(command, context: commandContext(chatID: chatID))
    }

    func runMenu(_ press: MenuPress, chatID: String) async {
        await CommandRouter.standard.press(press, context: commandContext(chatID: chatID))
    }

    func runInput(_ incoming: IncomingMessage, chatID: String) async {
        guard let name = awaitingInput[chatID] else { return }
        await CommandRouter.standard.receive(incoming, from: name, context: commandContext(chatID: chatID))
    }

    /// 登記或取消「這個聊天室有指令在等用戶打字回答」
    func expectInput(_ command: String?, chatID: String) {
        awaitingInput[chatID] = command
    }

    func commandContext(chatID: String) -> CommandContext {
        CommandContext(
            chatID: chatID, conversations: conversations, channel: channel, models: models,
            typing: typing, menus: menus, settings: settings,
            expectInput: { [weak self] command in await self?.expectInput(command, chatID: chatID) })
    }

    // MARK: - 中止

    /// 中止目前這一輪，並把排隊中的訊息一起丟掉。
    ///
    /// 不排隊、收到就處理（攔截在 ``handleMessage(_:)``）。取消會一路傳到模型請求和
    /// 正在跑的指令：指令那側會對整個程序群組送訊號，連它開出來的子孫一起停。
    func stopNow(chatID: String) async {
        // 喊停之前排進來的都不做了。沒有正在跑的那一輪時也要設，
        // 否則排隊中的訊息會在「現在沒有正在處理的工作」之後接著跑起來
        inbox.drop(through: lastID, chatID: chatID)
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

    /// 把排隊中的訊息交給正在跑的這一輪，不用等這一輪做完
    func takeWaiting(chatID: String) -> [String] {
        inbox.takeOpen(chatID: chatID)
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
}
