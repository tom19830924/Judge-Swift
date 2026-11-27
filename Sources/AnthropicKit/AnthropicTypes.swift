import Foundation

// Anthropic Messages API 的資料型別。欄位名稱照 API 的線路格式。

/// 訊息裡的一塊內容。目前只有文字，之後支援工具時會多幾種。
public struct AnthropicContentBlock: Codable, Sendable, Hashable {
    public var type: String
    public var text: String?
    /// 標了就是快取斷點，到這裡為止的內容會被快取
    public var cacheControl: AnthropicCacheControl?

    public init(type: String = "text", text: String? = nil, cacheControl: AnthropicCacheControl? = nil) {
        self.type = type
        self.text = text
        self.cacheControl = cacheControl
    }

    public static func text(_ text: String, cacheControl: AnthropicCacheControl? = nil) -> Self {
        AnthropicContentBlock(type: "text", text: text, cacheControl: cacheControl)
    }

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case cacheControl = "cache_control"
    }
}

/// 快取斷點標記。目前 API 只有 ephemeral 一種。
public struct AnthropicCacheControl: Codable, Sendable, Hashable {
    public var type: String

    public init(type: String = "ephemeral") {
        self.type = type
    }

    public static let ephemeral = AnthropicCacheControl()
}

public struct AnthropicMessage: Codable, Sendable, Hashable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    public var role: Role
    public var content: [AnthropicContentBlock]

    public init(role: Role, content: [AnthropicContentBlock]) {
        self.role = role
        self.content = content
    }

    public static func user(_ text: String, cacheControl: AnthropicCacheControl? = nil) -> Self {
        AnthropicMessage(role: .user, content: [.text(text, cacheControl: cacheControl)])
    }

    public static func assistant(_ text: String, cacheControl: AnthropicCacheControl? = nil) -> Self {
        AnthropicMessage(role: .assistant, content: [.text(text, cacheControl: cacheControl)])
    }
}

public struct AnthropicRequest: Encodable, Sendable {
    public var model: String
    public var maxTokens: Int
    /// system prompt 也可以分塊，才能標快取斷點
    public var system: [AnthropicContentBlock]
    public var messages: [AnthropicMessage]

    public init(
        model: String, maxTokens: Int, system: [AnthropicContentBlock], messages: [AnthropicMessage],
    ) {
        self.model = model
        self.maxTokens = maxTokens
        self.system = system
        self.messages = messages
    }

    enum CodingKeys: String, CodingKey {
        case model
        case maxTokens = "max_tokens"
        case system
        case messages
    }
}

/// 這次請求用掉多少 token。沒回報的欄位是 nil。
public struct AnthropicUsage: Decodable, Sendable, Hashable {
    /// 沒命中快取、這次實際送進去算的輸入量（不含快取讀寫）
    public var inputTokens: Int?
    public var outputTokens: Int?
    /// 這次寫進快取的量
    public var cacheCreationInputTokens: Int?
    /// 這次從快取讀到的量
    public var cacheReadInputTokens: Int?

    public init(
        inputTokens: Int? = nil, outputTokens: Int? = nil,
        cacheCreationInputTokens: Int? = nil, cacheReadInputTokens: Int? = nil,
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
    }

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
    }
}

public struct AnthropicResponse: Decodable, Sendable {
    public var content: [AnthropicContentBlock]
    /// end_turn、max_tokens、tool_use… 原樣保留，呼叫端自己解讀
    public var stopReason: String?
    public var usage: AnthropicUsage?

    public init(content: [AnthropicContentBlock], stopReason: String? = nil, usage: AnthropicUsage? = nil) {
        self.content = content
        self.stopReason = stopReason
        self.usage = usage
    }

    /// 把所有文字塊接起來
    public var text: String {
        content.filter { $0.type == "text" }.compactMap(\.text).joined()
    }

    enum CodingKeys: String, CodingKey {
        case content
        case stopReason = "stop_reason"
        case usage
    }
}
