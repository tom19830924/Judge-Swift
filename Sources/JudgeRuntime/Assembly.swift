import AnthropicKit
import Foundation
import JudgeCore
import JudgeNet
import TelegramKit

/// 依設定檔組出模型用戶端和通訊軟體。
/// 新增服務商或通訊軟體就在這裡多一個 case。
public enum Assembly {
    public static func makeModel(
        config: Config, environment: [String: String] = ProcessInfo.processInfo.environment,
    ) throws -> any ModelClient {
        switch config.provider.id {
        case "mixroute", "anthropic":
            let keyName = config.provider.id == "anthropic" ? "ANTHROPIC_API_KEY" : "MIXROUTE_API_KEY"
            guard let apiKey = environment[keyName], !apiKey.isEmpty else {
                throw RuntimeError.message("缺少環境變數 \(keyName)，請寫在代理人資料夾的 .env")
            }
            let defaultBase =
                config.provider.id == "anthropic" ? "https://api.anthropic.com" : "https://api.mixroute.ai"
            return AnthropicClient(
                baseUrl: try config.setting(\.provider, "baseUrl", default: defaultBase),
                apiKey: apiKey,
                model: try config.setting(\.provider, "model"),
                promptCache: environment["PROMPT_CACHE"] != "off",
            )
        default:
            throw RuntimeError.message("不認識的模型服務商：\(config.provider.id)")
        }
    }

    public static func makeChannel(
        config: Config, environment: [String: String] = ProcessInfo.processInfo.environment,
    ) throws -> any Channel {
        switch config.channel.id {
        case "telegram":
            guard let token = environment["TELEGRAM_BOT_TOKEN"], !token.isEmpty else {
                throw RuntimeError.message("缺少環境變數 TELEGRAM_BOT_TOKEN，請寫在代理人資料夾的 .env")
            }
            let allowed = Set(
                try config.setting(\.channel, "allowedUserIds")
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty })
            guard !allowed.isEmpty else {
                throw RuntimeError.message("至少要允許一個 Telegram user ID（channel.settings.allowedUserIds）")
            }
            return TelegramChannel(token: token, allowedUserIds: allowed)
        default:
            throw RuntimeError.message("不認識的通訊軟體：\(config.channel.id)")
        }
    }

    public static func channelName(id: String) -> String {
        switch id {
        case "telegram": return "Telegram"
        default: return id
        }
    }
}
