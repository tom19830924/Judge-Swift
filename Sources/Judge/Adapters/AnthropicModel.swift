import AnthropicKit
import Foundation
import Foundry

/// 把 Anthropic SDK 接到 Judge 的 ModelClient 協定上。
/// 兩邊互不認識：SDK 只管 API 格式，Judge 只管代理人的概念，翻譯的工作在這裡。
public struct AnthropicModel: ModelClient {
    public var model: String { client.model }
    let client: AnthropicClient
    /// 是否標記 prompt caching 斷點
    let promptCache: Bool

    public init(client: AnthropicClient, promptCache: Bool = true) {
        self.client = client
        self.promptCache = promptCache
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        let wire = client.makeRequest(
            system: Self.systemBlocks(request.system, promptCache: promptCache),
            messages: Self.messages(request.messages, promptCache: promptCache),
        )
        do {
            return Self.response(from: try await client.send(wire))
        } catch AnthropicError.contextTooLong(let detail) {
            // 翻成跟服務商無關的錯誤，上層才不用認識 Anthropic
            throw ModelError.contextTooLong(detail: detail)
        }
    }

    static func systemBlocks(_ system: String, promptCache: Bool) -> [AnthropicContentBlock] {
        [.text(system, cacheControl: promptCache ? .ephemeral : nil)]
    }

    /// 快取斷點標在最後兩則用戶訊息：最後一則讓下一次請求讀得到整段對話，
    /// 倒數第二則是上一次請求的結尾，確保這次一定命中上次寫入的快取
    /// （Anthropic 只往回找 20 個 block，一次很多來回時可能找不到）。
    static func messages(_ messages: [Message], promptCache: Bool) -> [AnthropicMessage] {
        let userIndexes = messages.indices.filter { messages[$0].role == .user }
        let marked = Set(promptCache ? userIndexes.suffix(2) : [])
        return messages.enumerated().map { index, message in
            AnthropicMessage(
                role: message.role == .user ? .user : .assistant,
                content: [.text(message.text, cacheControl: marked.contains(index) ? .ephemeral : nil)],
            )
        }
    }

    static func response(from response: AnthropicResponse) -> ModelResponse {
        ModelResponse(
            text: response.text,
            stopReason: stopReason(from: response.stopReason),
            rawStopReason: response.stopReason,
            usage: usage(from: response.usage),
        )
    }

    static func stopReason(from raw: String?) -> StopReason {
        switch raw {
        case "end_turn", "stop_sequence": return .end
        case "max_tokens": return .maxTokens
        default: return .other
        }
    }

    /// API 的 input_tokens 只算沒命中快取的部分，三個加起來才是這次送進去的總量
    static func usage(from usage: AnthropicUsage?) -> Usage? {
        guard let usage, let input = usage.inputTokens else { return nil }
        let write = usage.cacheCreationInputTokens ?? 0
        let read = usage.cacheReadInputTokens ?? 0
        return Usage(
            inputTokens: input + write + read,
            outputTokens: usage.outputTokens ?? 0,
            cacheWriteTokens: write,
            cacheReadTokens: read,
        )
    }
}

/// 用 Anthropic Messages API 的服務商定義。
/// 新增同格式的閘道只要在這裡多一項，不用改組裝的程式。
public enum AnthropicProviders {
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
        create: { try makeModel($0, apiKeyName: "ANTHROPIC_API_KEY") },
    )

    public static let mixroute = ProviderDefinition(
        id: "mixroute",
        displayName: "mixroute（Anthropic Messages 相容閘道）",
        fields: [
            SettingField(key: "MIXROUTE_API_KEY", label: "mixroute API key", secret: true),
            SettingField(key: "baseUrl", label: "API 網址", defaultValue: "https://api.mixroute.ai"),
            SettingField(key: "model", label: "模型", defaultValue: "claude-opus-5"),
        ],
        create: { try makeModel($0, apiKeyName: "MIXROUTE_API_KEY") },
    )

    public static let all: [ProviderDefinition] = [anthropic, mixroute]

    static func makeModel(_ settings: Settings, apiKeyName: String) throws -> AnthropicModel {
        let client = AnthropicClient(
            baseUrl: try requireSetting(settings, "baseUrl"),
            apiKey: try requireSetting(settings, apiKeyName),
            model: try requireSetting(settings, "model"),
        )
        // promptCache 預設開，設 "off" 可以關掉（例如閘道的快取出問題時）
        return AnthropicModel(client: client, promptCache: settings["promptCache"] != "off")
    }
}
