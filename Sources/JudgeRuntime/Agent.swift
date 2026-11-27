import Foundation
import JudgeCore
import JudgeNet

/// 對話迴圈：收到訊息 → 加進這個聊天室的歷史 → 問模型 → 回覆。
/// 第一版沒有工具、沒有持久化，重啟後對話從頭開始。
public actor Agent {
    let model: any ModelClient
    let channel: any Channel
    /// 每次推論都重讀，改完 IDENTITY.md 不用重啟
    let systemPrompt: @Sendable () -> String
    let logger: Logger
    /// 每個聊天室各自的對話歷史
    var histories: [String: [Message]] = [:]
    /// 每個聊天室最新排進去的工作，串起來確保同一個聊天室一次只處理一則訊息
    var queues: [String: Queued] = [:]
    var nextQueueId = 0
    /// 歷史最多留幾則，超過就丟掉最舊的（第一版的簡單防爆機制）
    let maxHistory: Int

    /// 排隊中的處理工作。id 用來判斷佇列尾端是不是還是自己（Task 不是物件，不能比對身分）
    struct Queued {
        var id: Int
        var task: Task<Void, Never>
    }

    public init(
        model: any ModelClient,
        channel: any Channel,
        maxHistory: Int = 100,
        logger: Logger = .standard,
        systemPrompt: @escaping @Sendable () -> String,
    ) {
        self.model = model
        self.channel = channel
        self.maxHistory = maxHistory
        self.logger = logger
        self.systemPrompt = systemPrompt
    }

    /// 收到訊息就排進該聊天室的佇列，馬上回來繼續收下一則
    public func handleMessage(_ incoming: IncomingMessage) {
        let previous = queues[incoming.chatId]?.task
        nextQueueId += 1
        let id = nextQueueId
        let task = Task { [weak self] in
            await previous?.value
            await self?.process(incoming)
            await self?.finishQueue(chatId: incoming.chatId, id: id)
        }
        queues[incoming.chatId] = Queued(id: id, task: task)
    }

    /// 等所有排隊中的訊息處理完（測試用）
    public func drain() async {
        while let queued = queues.values.first {
            await queued.task.value
        }
    }

    /// 佇列尾端還是自己時才清掉，不然會把後面排進來的工作弄丟
    func finishQueue(chatId: String, id: Int) {
        if queues[chatId]?.id == id { queues[chatId] = nil }
    }

    func process(_ incoming: IncomingMessage) async {
        let chatId = incoming.chatId
        let text = incoming.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/") {
            await runCommand(text, chatId: chatId)
            return
        }

        var history = histories[chatId] ?? []
        history.append(.user(text))
        logger.log(chat: chatId, "收到訊息（\(text.count) 字），上下文 \(history.count) 則")

        let typing = startTyping(chatId: chatId)
        defer { typing.cancel() }
        let started = ContinuousClock.now

        do {
            let response = try await model.complete(
                ModelRequest(system: systemPrompt(), messages: history))
            let elapsed = ContinuousClock.now - started
            if let usage = response.usage { logger.log(chat: chatId, usageText(usage)) }

            let reply = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if reply.isEmpty {
                // 空回應不留進歷史，否則下一輪會送出空訊息被 API 拒絕
                histories[chatId] = trimmed(history)
                logger.log(
                    chat: chatId,
                    "模型沒有回覆內容（stop_reason: \(response.rawStopReason ?? "未知")），花 \(durationText(elapsed))")
                try await channel.send(
                    chatId: chatId, text: "（模型沒有回覆內容，停止原因：\(response.rawStopReason ?? "未知")）")
                return
            }

            history.append(.assistant(reply))
            histories[chatId] = trimmed(history)
            logger.log(chat: chatId, "回覆 \(reply.count) 字，花 \(durationText(elapsed))")
            try await channel.send(chatId: chatId, text: reply)
        } catch {
            // 這一輪失敗就不把用戶訊息留在歷史裡，下次重問才不會帶著半截對話
            logger.log(chat: chatId, "處理失敗：\(errorMessage(error))")
            try? await channel.send(chatId: chatId, text: "出錯了：\(errorMessage(error))")
        }
    }

    func runCommand(_ text: String, chatId: String) async {
        let name = text.split(separator: " ").first.map(String.init) ?? text
        logger.log(chat: chatId, "指令 \(name)")
        switch name {
        case "/new":
            histories[chatId] = []
            try? await channel.send(chatId: chatId, text: "已開始新的一段對話。")
        case "/status":
            let count = histories[chatId]?.count ?? 0
            try? await channel.send(chatId: chatId, text: "模型：\(model.model)\n這段對話 \(count) 則訊息")
        default:
            try? await channel.send(chatId: chatId, text: "不認識的指令：\(name)")
        }
    }

    /// 推論期間持續顯示「正在輸入中」，效果只維持幾秒所以要定期重送
    func startTyping(chatId: String) -> Task<Void, Never> {
        let channel = channel
        return Task {
            while !Task.isCancelled {
                try? await channel.typing(chatId: chatId)
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }

    /// 超過上限就丟掉最舊的。丟完開頭若是模型回覆就一併丟掉，因為對話必須從用戶訊息開始。
    func trimmed(_ history: [Message]) -> [Message] {
        guard history.count > maxHistory else { return history }
        var kept = Array(history.suffix(maxHistory))
        while let first = kept.first, first.role == .assistant { kept.removeFirst() }
        return kept
    }
}
