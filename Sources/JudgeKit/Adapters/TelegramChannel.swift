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
    let allowedUserIds: Set<String>
    let retryDelay: Duration
    let logger: Logger

    public init(
        client: TelegramClient,
        allowedUserIds: Set<String>,
        retryDelay: Duration = defaultRetryDelay,
        logger: Logger = .standard,
    ) {
        self.client = client
        self.allowedUserIds = allowedUserIds
        self.retryDelay = retryDelay
        self.logger = logger
    }

    public func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws {
        var offset: Int64 = 0
        while true {
            try Task.checkCancellation()
            do {
                for update in try await client.getUpdates(offset: offset) {
                    offset = update.updateId + 1
                    guard let incoming = incoming(from: update) else { continue }
                    await onMessage(incoming)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // 網路不穩、Telegram 暫時掛掉都不該讓代理人停掉，等一下再試
                logger.log("Telegram 收訊息失敗，重試中：\(errorMessage(error))")
                try await Task.sleep(for: retryDelay)
            }
        }
    }

    public func send(chatId: String, text: String) async throws {
        try await client.sendMessage(chatId: chatId, text: text)
    }

    public func typing(chatId: String) async throws {
        try await client.sendChatAction(chatId: chatId)
    }

    /// 把一筆 update 轉成內部訊息；不該處理的（非私訊、不在白名單、沒有文字）回 nil
    func incoming(from update: TelegramUpdate) -> IncomingMessage? {
        guard let message = update.message, let text = message.text, let from = message.from else {
            return nil
        }
        let userId = String(from.id)
        guard message.chat.type == "private", allowedUserIds.contains(userId) else {
            logger.log("忽略：帳號 \(userId)，聊天類型 \(message.chat.type)")
            return nil
        }
        return IncomingMessage(chatId: String(message.chat.id), userId: userId, text: text)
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
                try requireSetting(settings, "allowedUserIds")
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty })
            guard !allowed.isEmpty else {
                throw MissingSettings(owner: "Telegram", labels: ["至少一個允許的 user ID"])
            }
            return TelegramChannel(
                client: TelegramClient(token: try requireSetting(settings, "TELEGRAM_BOT_TOKEN")),
                allowedUserIds: allowed,
                logger: logger,
            )
        },
    )
}
