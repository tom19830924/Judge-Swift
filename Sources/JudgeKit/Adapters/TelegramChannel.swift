import Foundation
import Foundry
import TelegramKit

/// 記住每個聊天室最新一則帶按鈕的訊息。
///
/// 按鈕的 payload 會變成一則普通訊息接在對話的最後面，所以按下舊問題的按鈕時，
/// 那句回答會脫離它原本的上下文（中間可能隔了幾十則訊息，甚至已經 /new 換了一段對話），
/// 代理人只會看到突然冒出來的一句話。寧可明確拒絕，也不要產生錯亂的對話。
actor LatestPrompt {
    private var messageIDs: [String: Int64] = [:]

    /// 送出新的按鈕就讓同一個聊天室的舊按鈕失效
    func record(chatID: String, messageID: Int64) {
        messageIDs[chatID] = messageID
    }

    func isLatest(chatID: String, messageID: Int64) -> Bool {
        messageIDs[chatID] == messageID
    }
}

/// 把 Telegram SDK 接到 Judge 的 Channel 協定上。
/// 白名單過濾和長輪詢的重試策略屬於代理人這一側的決定，所以放在這裡而不是 SDK。
public struct TelegramChannel: Channel {
    /// 收訊息失敗後等多久再試
    public static let defaultRetryDelay = Duration.seconds(3)
    /// 按下已經失效的按鈕時，顯示在原問題後面的說明
    static let expiredNote = "⏹ 這個問題已經過去了"

    let client: TelegramClient
    /// 只處理這些帳號的私訊。這是唯一的門，因為任何人都找得到這個 bot。
    let allowedUserIDs: Set<String>
    let retryDelay: Duration
    let logger: Logger
    /// 只有最新一則問題的按鈕能按。重啟後清空，舊按鈕一律失效——
    /// 重啟後代理人對當時的狀況也沒有記憶了。
    let latestPrompt = LatestPrompt()

    public init(
        client: TelegramClient,
        allowedUserIDs: Set<String>,
        retryDelay: Duration = defaultRetryDelay,
        logger: Logger = .standard,
    ) {
        self.client = client
        self.allowedUserIDs = allowedUserIDs
        self.retryDelay = retryDelay
        self.logger = logger
    }

    public func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws {
        var offset: Int64 = 0
        while true {
            try Task.checkCancellation()
            do {
                for update in try await client.getUpdates(offset: offset) {
                    offset = update.updateID + 1
                    if let query = update.callbackQuery {
                        await handle(query, onMessage: onMessage)
                        continue
                    }
                    guard let incoming = incoming(from: update) else { continue }
                    await onMessage(incoming)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // 網路不穩、Telegram 暫時掛掉都不該讓代理人停掉，等一下再試
                logger.log("Telegram 收訊息失敗，重試中：\(error.readableMessage)")
                try await Task.sleep(for: retryDelay)
            }
        }
    }

    public func send(chatID: String, text: String, buttons: [ChoiceButton]) async throws {
        let markup = Self.markup(for: buttons)
        let sent = try await client.sendMessage(chatID: chatID, text: text, replyMarkup: markup)
        // 按鈕只掛在最後一則（長訊息會被拆開），所以記的也是那一則
        if markup != nil, let last = sent.last {
            await latestPrompt.record(chatID: chatID, messageID: last.messageID)
        }
    }

    public func typing(chatID: String) async throws {
        try await client.sendChatAction(chatID: chatID)
    }

    /// 狀態訊息靜音送出：長任務期間會更新好幾次，每次都讓手機響很吵。
    /// 改寫失敗（網路問題、內容沒變）不影響任務本身，所以只記 log。
    public func sendStatus(chatID: String, text: String) async throws -> StatusMessage {
        let sent = try await client.sendMessage(
            chatID: chatID, text: text, disableNotification: true)
        guard let messageID = sent.last?.messageID else { return .unsupported }
        let client = client
        let logger = logger
        return StatusMessage { updated in
            do {
                try await client.editMessageText(
                    chatID: chatID, messageID: messageID, text: updated, replyMarkup: nil)
            } catch {
                logger.log(tag: chatID, "更新狀態訊息失敗：\(error.readableMessage)")
            }
        }
    }

    /// Telegram 的 setMyCommands 是整份覆蓋，所以不用先刪：
    /// 送出目前支援的清單，上一版留下的指令就會跟著消失。
    public func setCommands(_ commands: [Command]) async throws {
        try await client.setMyCommands(
            commands.map { TelegramCommand(command: $0.name, description: $0.description) })
    }

    /// 按鈕的 payload 當成 callback_data：按下去就等於用戶打了那句話，不用在本地存任何狀態，
    /// 重啟後舊訊息上的按鈕照樣能用。payload 塞不進 64 bytes 的 callback_data 時直接略過。
    static func markup(for buttons: [ChoiceButton]) -> InlineKeyboardMarkup? {
        let usable =
            buttons
            .filter { $0.payload.utf8.count <= InlineKeyboardButton.maxCallbackDataBytes }
            .map { InlineKeyboardButton(text: $0.label, callbackData: $0.payload) }
        return usable.isEmpty ? nil : InlineKeyboardMarkup(oneButtonPerRow: usable)
    }

    /// 處理一次按鈕事件：先回報收到（手機上的按鈕才會停止轉圈），
    /// 再判斷這顆按鈕是不是還有效，有效才轉成訊息交給代理人。
    func handle(
        _ query: TelegramCallbackQuery, onMessage: @escaping @Sendable (IncomingMessage) async -> Void
    ) async {
        try? await client.answerCallbackQuery(id: query.id)
        guard let incoming = incoming(from: query), let message = query.message else { return }

        guard await latestPrompt.isLatest(chatID: incoming.chatID, messageID: message.messageID)
        else {
            // 過期的按鈕只留下說明，不產生訊息：那句回答已經接不回原本的上下文了
            logger.log(tag: incoming.chatID, "忽略過期按鈕：\(incoming.text)")
            // 接在同一行：這不是用戶的答案，而是這則訊息的下場
            await mark(message, with: Self.expiredNote, separator: " → ")
            return
        }
        // 選項清單塌縮成只剩按下去的那一項，看起來跟原本的按鈕列是連續的
        await mark(message, with: query.data ?? "", separator: "\n")
        await onMessage(incoming)
    }

    /// 把問題那則改寫成「問題 + 結果」並移除按鈕，避免重複按。失敗不影響訊息本身的處理。
    func mark(_ message: TelegramMessage, with result: String, separator: String) async {
        let question = message.text ?? ""
        let text =
            switch (question.isEmpty, result.isEmpty) {
            case (true, _): result
            case (_, true): question
            case (false, false): question + separator + result
            }
        try? await client.editMessageText(
            chatID: String(message.chat.id), messageID: message.messageID, text: text)
    }

    /// 把一筆 update 轉成內部訊息；不該處理的（非私訊、不在白名單、沒有文字）回 nil
    func incoming(from update: TelegramUpdate) -> IncomingMessage? {
        guard let message = update.message, let text = message.text, let from = message.from else {
            return nil
        }
        return incoming(text: text, from: from, chat: message.chat)
    }

    /// 按下按鈕等同用戶把按鈕上的字打出來傳送，所以轉成一般的訊息，Agent 不用認識按鈕
    func incoming(from query: TelegramCallbackQuery) -> IncomingMessage? {
        guard let data = query.data, let chat = query.message?.chat else { return nil }
        return incoming(text: data, from: query.from, chat: chat)
    }

    /// 白名單和私訊的檢查，訊息和按鈕事件共用
    func incoming(text: String, from: TelegramUser, chat: TelegramChat) -> IncomingMessage? {
        let userID = String(from.id)
        guard chat.type == "private", allowedUserIDs.contains(userID) else {
            logger.log("忽略：帳號 \(userID)，聊天類型 \(chat.type)")
            return nil
        }
        return IncomingMessage(chatID: String(chat.id), userID: userID, text: text)
    }
}

/// Telegram 通訊軟體的定義：需要哪些設定、怎麼建立。
public enum TelegramChannelProvider {
    public static let definition = ChannelDefinition(
        id: "telegram",
        displayName: "Telegram",
        fields: [
            SettingField(
                key: "TELEGRAM_BOT_TOKEN", label: "Bot token", secret: true,
                hint: "在 Telegram 找 @BotFather 建立 bot 取得"),
            SettingField(
                key: "allowedUserIds", label: "允許的 TG user ID（多個用逗號分隔）",
                hint: "傳訊息給 @userinfobot 可以查到自己的 ID。只有這些帳號的私訊會被處理"),
        ],
        create: { settings, logger in
            let allowed = Set(
                try settings.require("allowedUserIds")
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty })
            guard !allowed.isEmpty else {
                throw MissingSettings(owner: "Telegram", labels: ["至少一個允許的 user ID"])
            }
            return TelegramChannel(
                client: TelegramClient(token: try settings.require("TELEGRAM_BOT_TOKEN")),
                allowedUserIDs: allowed,
                logger: logger,
            )
        },
    )
}
