import Foundation
import Foundry
import TelegramKit

/// 把 Telegram SDK 接到 Judge 的 Channel 協定上。
/// 白名單過濾和長輪詢的重試策略屬於代理人這一側的決定，所以放在這裡而不是 SDK。
public struct TelegramChannel: Channel {
    /// 收訊息失敗後等多久再試
    public static let defaultRetryDelay = Duration.seconds(3)

    let client: TelegramClient
    /// 只處理這些帳號的私訊。這是唯一的門，因為任何人都找得到這個 bot。
    let allowedUserIDs: Set<String>
    let retryDelay: Duration
    let logger: Logger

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
                        guard let incoming = incoming(from: query) else {
                            // 不處理也要回覆，否則用戶手機上的按鈕會一直轉圈
                            try? await client.answerCallbackQuery(id: query.id)
                            continue
                        }
                        await settle(query)
                        await onMessage(incoming)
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
        try await client.sendMessage(
            chatID: chatID, text: text, replyMarkup: Self.markup(for: buttons))
    }

    public func typing(chatID: String) async throws {
        try await client.sendChatAction(chatID: chatID)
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

    /// 處理完按鈕事件：回報已收到（手機上的按鈕才會停止轉圈），並把原訊息改成
    /// 「問題 → 選項」且移除按鈕，避免重複按。失敗不影響訊息本身的處理。
    func settle(_ query: TelegramCallbackQuery) async {
        try? await client.answerCallbackQuery(id: query.id)
        guard let message = query.message, let choice = query.data else { return }
        let question = message.text ?? ""
        try? await client.editMessageText(
            chatID: String(message.chat.id), messageID: message.messageID,
            text: question.isEmpty ? choice : "\(question) → \(choice)")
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
