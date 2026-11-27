import Foundation

// Anthropic Messages API 的線路格式。第一版只處理純文字。

struct WireMessage: Encodable {
    var role: String
    var content: [WireContentBlock]
}

struct WireContentBlock: Encodable {
    var type: String
    var text: String
    var cacheControl: CacheControl?

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case cacheControl = "cache_control"
    }

    struct CacheControl: Encodable {
        var type: String = "ephemeral"
    }
}

struct WireSystemBlock: Encodable {
    var type: String = "text"
    var text: String
    var cacheControl: WireContentBlock.CacheControl?

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case cacheControl = "cache_control"
    }
}

struct WireRequest: Encodable {
    var model: String
    var maxTokens: Int
    var system: [WireSystemBlock]
    var messages: [WireMessage]

    enum CodingKeys: String, CodingKey {
        case model
        case maxTokens = "max_tokens"
        case system
        case messages
    }
}

struct WireResponseBlock: Decodable {
    var type: String
    var text: String?
}

struct WireUsage: Decodable {
    var inputTokens: Int?
    var outputTokens: Int?
    var cacheCreationInputTokens: Int?
    var cacheReadInputTokens: Int?

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
    }
}

struct WireResponse: Decodable {
    var content: [WireResponseBlock]
    var stopReason: String?
    var usage: WireUsage?

    enum CodingKeys: String, CodingKey {
        case content
        case stopReason = "stop_reason"
        case usage
    }
}
