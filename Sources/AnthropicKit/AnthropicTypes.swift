import Foundation
import Foundry

// Anthropic Messages API 的資料型別。欄位名稱照 API 的線路格式。

/// 訊息裡的一塊內容：text、tool_use（模型要呼叫工具）、tool_result（執行結果）。
/// 三種共用一個結構，用不到的欄位留 nil，編碼時就不會出現。
public struct AnthropicContentBlock: Codable, Sendable, Hashable {
    public var type: String
    public var text: String?
    /// tool_use：這次呼叫的 id，tool_result 要用同一個 id 配回去
    public var id: String?
    /// tool_use：工具名稱
    public var name: String?
    /// tool_use：工具參數
    public var input: JSONValue?
    /// tool_result：對應的 tool_use id
    public var toolUseID: String?
    /// tool_result：執行結果的文字
    public var content: String?
    /// tool_result：這次執行是不是失敗了
    public var isError: Bool?
    /// thinking：模型的推理文字
    public var thinking: String?
    /// thinking：這段推理的簽章。下一次請求要原樣帶回，API 才認。
    public var signature: String?
    /// redacted_thinking：被安全系統遮掉的推理，加密過的內容，要原樣帶回
    public var data: String?
    /// 標了就是快取斷點，到這裡為止的內容會被快取
    public var cacheControl: AnthropicCacheControl?

    public init(
        type: String = "text",
        text: String? = nil,
        id: String? = nil,
        name: String? = nil,
        input: JSONValue? = nil,
        toolUseID: String? = nil,
        content: String? = nil,
        isError: Bool? = nil,
        thinking: String? = nil,
        signature: String? = nil,
        data: String? = nil,
        cacheControl: AnthropicCacheControl? = nil,
    ) {
        self.type = type
        self.text = text
        self.id = id
        self.name = name
        self.input = input
        self.toolUseID = toolUseID
        self.content = content
        self.isError = isError
        self.thinking = thinking
        self.signature = signature
        self.data = data
        self.cacheControl = cacheControl
    }

    public static func text(_ text: String, cacheControl: AnthropicCacheControl? = nil) -> Self {
        AnthropicContentBlock(type: "text", text: text, cacheControl: cacheControl)
    }

    public static func toolUse(
        id: String, name: String, input: JSONValue, cacheControl: AnthropicCacheControl? = nil,
    ) -> Self {
        AnthropicContentBlock(
            type: "tool_use", id: id, name: name, input: input, cacheControl: cacheControl)
    }

    public static func toolResult(
        toolUseID: String, content: String, isError: Bool = false,
        cacheControl: AnthropicCacheControl? = nil,
    ) -> Self {
        AnthropicContentBlock(
            type: "tool_result", toolUseID: toolUseID, content: content, isError: isError,
            cacheControl: cacheControl)
    }

    /// 推理塊。送回去時 thinking 和 signature 都要跟當初收到的一模一樣。
    public static func thinking(_ thinking: String, signature: String) -> Self {
        AnthropicContentBlock(type: "thinking", thinking: thinking, signature: signature)
    }

    /// 被遮掉的推理塊。`data` 要跟當初收到的一模一樣。
    public static func redactedThinking(data: String) -> Self {
        AnthropicContentBlock(type: "redacted_thinking", data: data)
    }

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case id
        case name
        case input
        case toolUseID = "tool_use_id"
        case content
        case isError = "is_error"
        case thinking
        case signature
        case data
        case cacheControl = "cache_control"
    }
}

/// 給模型用的工具描述
public struct AnthropicTool: Codable, Sendable, Hashable {
    public var name: String
    public var description: String
    /// JSON Schema
    public var inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case inputSchema = "input_schema"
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

/// 推理的設定。整個欄位不送時由模型決定：Opus 5 之後的模型預設就會推理。
///
/// 舊寫法 `{type: "enabled", budget_tokens: N}` 在新模型上會回 400，所以不提供。
/// 推理多寡改用 ``AnthropicOutputConfig/effort`` 控制。
public struct AnthropicThinking: Encodable, Sendable, Hashable {
    public var type: String
    /// 推理文字怎麼回傳：`summarized` 是看得懂的摘要，`omitted` 是空字串（新模型的預設）。
    /// 只影響看不看得到，推理照樣進行、照樣計費。
    public var display: String?

    /// 模型自己決定要不要推理、推理多少
    public static func adaptive(display: String? = "summarized") -> Self {
        AnthropicThinking(type: "adaptive", display: display)
    }

    /// 關掉推理。有些模型不給關（例如 Opus 5.5），有些只在 effort 為 high 以下才給關，送了會 400。
    public static let disabled = AnthropicThinking(type: "disabled", display: nil)
}

/// 要模型多用力。不只影響推理深度，也影響工具呼叫的次數和回答的長度。
public enum AnthropicEffort: String, Codable, Sendable, Hashable, CaseIterable {
    case low, medium, high, xhigh, max
}

/// 請求的 `output_config` 欄位
public struct AnthropicOutputConfig: Encodable, Sendable, Hashable {
    public var effort: AnthropicEffort?

    public init(effort: AnthropicEffort? = nil) {
        self.effort = effort
    }
}

public struct AnthropicRequest: Encodable, Sendable {
    public var model: String
    public var maxTokens: Int
    /// system prompt 也可以分塊，才能標快取斷點
    public var system: [AnthropicContentBlock]
    public var messages: [AnthropicMessage]
    /// 沒有工具時整個欄位不送：有些相容閘道不接受空陣列
    public var tools: [AnthropicTool]?
    /// 沒設定時是 nil，整個欄位不送，由模型用預設值
    public var thinking: AnthropicThinking?
    /// 沒設定時是 nil，整個欄位不送
    public var outputConfig: AnthropicOutputConfig?

    public init(
        model: String, maxTokens: Int, system: [AnthropicContentBlock], messages: [AnthropicMessage],
        tools: [AnthropicTool]? = nil, thinking: AnthropicThinking? = nil,
        outputConfig: AnthropicOutputConfig? = nil,
    ) {
        self.model = model
        self.maxTokens = maxTokens
        self.system = system
        self.messages = messages
        self.tools = tools
        self.thinking = thinking
        self.outputConfig = outputConfig
    }

    enum CodingKeys: String, CodingKey {
        case model
        case maxTokens = "max_tokens"
        case system
        case messages
        case tools
        case thinking
        case outputConfig = "output_config"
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
    /// 每個區塊收到時的原文，`rawContent[i]` 對應 `content[i]`。
    /// 型別只認得用得到的欄位，原文連不認得的欄位都留著，要完整保存時用這個。
    public var rawContent: [JSONValue]
    /// end_turn、max_tokens、tool_use… 原樣保留，呼叫端自己解讀
    public var stopReason: String?
    public var usage: AnthropicUsage?

    /// 沒給 `rawContent` 的話從 `content` 編回去
    public init(
        content: [AnthropicContentBlock], rawContent: [JSONValue]? = nil, stopReason: String? = nil,
        usage: AnthropicUsage? = nil,
    ) {
        self.content = content
        self.rawContent = rawContent ?? content.map { (try? JSONValue(encoding: $0)) ?? .null }
        self.stopReason = stopReason
        self.usage = usage
    }

    /// 內容先解成原文，再從原文解成型別，兩份才保證一一對應
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rawContent = try container.decodeIfPresent([JSONValue].self, forKey: .content) ?? []
        content = try rawContent.map { try $0.decode(as: AnthropicContentBlock.self) }
        stopReason = try container.decodeIfPresent(String.self, forKey: .stopReason)
        usage = try container.decodeIfPresent(AnthropicUsage.self, forKey: .usage)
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
