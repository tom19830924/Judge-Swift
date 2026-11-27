import Foundation
import JudgeCore
import JudgeNet

/// 用 Anthropic Messages API 的服務商。
/// 自己宣告需要哪些設定和怎麼建立用戶端，組裝的程式不用認識 Anthropic。
public enum AnthropicProviders {
    /// Anthropic 官方
    public static let anthropic = ProviderDefinition(
        id: "anthropic",
        displayName: "Anthropic",
        fields: [
            SettingField(
                key: "ANTHROPIC_API_KEY", label: "Anthropic API key", secret: true,
                hint: "在 console.anthropic.com 取得"),
            SettingField(key: "baseUrl", label: "API 網址", defaultValue: "https://api.anthropic.com"),
            SettingField(key: "model", label: "模型", defaultValue: "claude-sonnet-4-5"),
        ],
        create: { try makeClient($0, apiKeyName: "ANTHROPIC_API_KEY") },
    )

    /// mixroute：相容 Anthropic Messages 格式的閘道
    public static let mixroute = ProviderDefinition(
        id: "mixroute",
        displayName: "mixroute（Anthropic Messages 相容閘道）",
        fields: [
            SettingField(key: "MIXROUTE_API_KEY", label: "mixroute API key", secret: true),
            SettingField(key: "baseUrl", label: "API 網址", defaultValue: "https://api.mixroute.ai"),
            SettingField(key: "model", label: "模型", defaultValue: "claude-opus-5"),
        ],
        create: { try makeClient($0, apiKeyName: "MIXROUTE_API_KEY") },
    )

    public static let all: [ProviderDefinition] = [anthropic, mixroute]

    static func makeClient(_ settings: Settings, apiKeyName: String) throws -> AnthropicClient {
        AnthropicClient(
            baseUrl: try requireSetting(settings, "baseUrl"),
            apiKey: try requireSetting(settings, apiKeyName),
            model: try requireSetting(settings, "model"),
            // promptCache 預設開，設 "off" 可以關掉（例如閘道的快取出問題時）
            promptCache: settings["promptCache"] != "off",
        )
    }
}
