import Foundation
import Foundry

// OpenAI Responses API（/v1/responses）的資料型別。欄位名稱照 API 的線路格式。

/// 給模型用的工具描述（function 工具）
public struct OpenAITool: Encodable, Sendable, Hashable {
    public var type: String
    public var name: String
    public var description: String
    /// JSON Schema
    public var parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.type = "function"
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

/// 推理的設定。`summary` 要設才會回推理摘要（auto 或 detailed），不設就只有加密內容。
public struct OpenAIReasoning: Encodable, Sendable, Hashable {
    /// none / minimal / low / medium / high / xhigh；nil 不送，交給模型預設
    public var effort: String?
    public var summary: String?

    public init(effort: String? = nil, summary: String? = nil) {
        self.effort = effort
        self.summary = summary
    }
}

/// 請求。`input` 的項目種類很多（訊息、推理、工具呼叫、工具結果），
/// 而且送回去的項目常常是收到時的原文，所以直接用 JSON，由呼叫端組。
public struct OpenAIRequest: Encodable, Sendable {
    public var model: String
    /// system prompt
    public var instructions: String?
    public var input: [JSONValue]
    /// 沒有工具時整個欄位不送
    public var tools: [OpenAITool]?
    public var reasoning: OpenAIReasoning?
    /// 例如 `reasoning.encrypted_content`：不存對話（store: false）時要它才拿得到加密推理
    public var include: [String]?
    /// 要不要讓服務商存這次對話。每次都自己送完整歷史的話設 false
    public var store: Bool
    public var maxOutputTokens: Int
    /// 要不要用串流回。nil 不送；ChatGPT 訂閱的端點只接受串流
    public var stream: Bool?

    public init(
        model: String, instructions: String?, input: [JSONValue], tools: [OpenAITool]? = nil,
        reasoning: OpenAIReasoning? = nil, include: [String]? = nil, store: Bool = false,
        maxOutputTokens: Int,
    ) {
        self.model = model
        self.instructions = instructions
        self.input = input
        self.tools = tools
        self.reasoning = reasoning
        self.include = include
        self.store = store
        self.maxOutputTokens = maxOutputTokens
    }

    enum CodingKeys: String, CodingKey {
        case model, instructions, input, tools, reasoning, include, store, stream
        case maxOutputTokens = "max_output_tokens"
    }
}

/// 回應 `output` 裡的一個項目。三種共用一個結構，用不到的欄位是 nil：
/// `message`（文字）、`reasoning`（推理）、`function_call`（工具呼叫）。
public struct OpenAIOutputItem: Decodable, Sendable, Hashable {
    public var type: String
    /// 項目本身的 id（`msg_`、`rs_`、`fc_` 開頭）
    public var id: String?
    /// message：內容片段，文字在 type 是 `output_text` 的那幾片
    public var content: [Part]?
    /// reasoning：推理摘要
    public var summary: [Part]?
    /// reasoning：加密的推理內容，請求有 include 才會回
    public var encryptedContent: String?
    /// function_call：用來對應工具結果的 id（`call_` 開頭），不是項目的 id
    public var callID: String?
    /// function_call：工具名稱
    public var name: String?
    /// function_call：參數，是 JSON **字串**
    public var arguments: String?

    public struct Part: Decodable, Sendable, Hashable {
        public var type: String
        public var text: String?
    }

    /// message 的文字，或 reasoning 的摘要，片段接起來
    public var text: String {
        let parts =
            type == "reasoning" ? (summary ?? []) : (content ?? []).filter { $0.type == "output_text" }
        return parts.compactMap(\.text).joined()
    }

    enum CodingKeys: String, CodingKey {
        case type, id, content, summary, name, arguments
        case encryptedContent = "encrypted_content"
        case callID = "call_id"
    }
}

public struct OpenAIUsage: Decodable, Sendable, Hashable {
    /// 送進去的總量，**含**快取命中的部分
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var inputTokensDetails: Details?
    public var outputTokensDetails: Details?

    public struct Details: Decodable, Sendable, Hashable {
        public var cachedTokens: Int?
        public var reasoningTokens: Int?

        enum CodingKeys: String, CodingKey {
            case cachedTokens = "cached_tokens"
            case reasoningTokens = "reasoning_tokens"
        }
    }

    public init(
        inputTokens: Int? = nil, outputTokens: Int? = nil, inputTokensDetails: Details? = nil,
        outputTokensDetails: Details? = nil,
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.inputTokensDetails = inputTokensDetails
        self.outputTokensDetails = outputTokensDetails
    }

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case inputTokensDetails = "input_tokens_details"
        case outputTokensDetails = "output_tokens_details"
    }
}

/// 回應。沒有像 Anthropic 那樣的停止原因：要不要呼叫工具看 `output` 裡有沒有 function_call，
/// 被截斷看 `status` 是不是 incomplete。
public struct OpenAIResponse: Decodable, Sendable {
    public var id: String?
    /// completed、incomplete…
    public var status: String?
    public var output: [OpenAIOutputItem]
    /// 每個項目收到時的原文，`rawOutput[i]` 對應 `output[i]`
    public var rawOutput: [JSONValue]
    /// status 是 incomplete 時的原因，例如 max_output_tokens
    public var incompleteReason: String?
    public var usage: OpenAIUsage?

    /// 項目先解成原文，再從原文解成型別，兩份才保證一一對應
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        rawOutput = try container.decodeIfPresent([JSONValue].self, forKey: .output) ?? []
        output = try rawOutput.map { try $0.decode(as: OpenAIOutputItem.self) }
        incompleteReason = try container.decodeIfPresent(JSONValue.self, forKey: .incompleteDetails)?[
            "reason"]?
            .stringValue
        usage = try container.decodeIfPresent(OpenAIUsage.self, forKey: .usage)
    }

    enum CodingKeys: String, CodingKey {
        case id, status, output, usage
        case incompleteDetails = "incomplete_details"
    }
}
