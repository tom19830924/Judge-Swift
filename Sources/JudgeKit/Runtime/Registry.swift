import Foundation

/// 有哪些模型 API 格式和通訊軟體可以用。
/// 新增一個：在對應的轉接器寫好定義，再登記到這裡的清單。
public enum Registry {
    public static let apis: [ModelAPI] = [
        AnthropicAPI.definition, OpenAIAPI.definition, GeminiAPI.definition,
    ]
    public static let channels: [ChannelDefinition] = [TelegramChannelProvider.definition]

    /// 名稱先保留、還沒實作的格式。填了要講清楚是還沒做，不是打錯字。
    ///
    /// `openai-compatible`（/chat/completions）刻意先不做：通用端點送不回推理，
    /// 各閘道的擴充也不一致。真的要接只有這種端點的服務時再做。
    public static let reservedAPIs = ["openai-compatible"]

    public static func api(id: String) throws -> ModelAPI {
        if let found = apis.first(where: { $0.id == id }) { return found }
        guard !reservedAPIs.contains(id) else {
            throw RuntimeError.message("api「\(id)」還不支援。可用的有：\(apis.map(\.id).joined(separator: "、"))")
        }
        throw UnknownComponent(kind: "模型 API", id: id, available: apis.map(\.id))
    }

    public static func channel(id: String) throws -> ChannelDefinition {
        guard let found = channels.first(where: { $0.id == id }) else {
            throw UnknownComponent(kind: "通訊軟體", id: id, available: channels.map(\.id))
        }
        return found
    }
}
