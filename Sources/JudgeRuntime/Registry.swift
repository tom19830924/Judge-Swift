import AnthropicKit
import Foundation
import JudgeCore
import TelegramKit

/// 有哪些模型服務商和通訊軟體可以用。
/// 新增一個：在對應的 kit 寫好定義，再登記到這裡的清單。
public enum Registry {
    public static let providers: [ProviderDefinition] = AnthropicProviders.all
    public static let channels: [ChannelDefinition] = [TelegramChannelDefinition.definition]

    public static func provider(id: String) throws -> ProviderDefinition {
        guard let found = providers.first(where: { $0.id == id }) else {
            throw UnknownComponent(kind: "模型服務商", id: id, available: providers.map(\.id))
        }
        return found
    }

    public static func channel(id: String) throws -> ChannelDefinition {
        guard let found = channels.first(where: { $0.id == id }) else {
            throw UnknownComponent(kind: "通訊軟體", id: id, available: channels.map(\.id))
        }
        return found
    }
}
