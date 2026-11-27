import Foundation
import JudgeCore

/// Telegram 通訊軟體的定義：需要哪些設定、怎麼建立。
public enum TelegramChannelDefinition {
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
                token: try requireSetting(settings, "TELEGRAM_BOT_TOKEN"),
                allowedUserIds: allowed,
                logger: logger,
            )
        },
    )
}
