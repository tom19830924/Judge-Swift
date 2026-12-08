import Foundation
import Foundry

// Gemini 原生 API（models/{model}:generateContent）的資料型別。欄位名稱照 API 的線路格式。

/// 一則訊息。角色只有 user 和 model（不是 assistant）。
/// `parts` 直接用 JSON：送回去的 part 常常是收到時的原文（簽章要留在原本那個 part 上）。
public struct GeminiContent: Codable, Sendable, Hashable {
    /// system instruction 沒有角色
    public var role: String?
    public var parts: [JSONValue]

    public init(role: String?, parts: [JSONValue]) {
        self.role = role
        self.parts = parts
    }
}

public struct GeminiFunctionDeclaration: Encodable, Sendable, Hashable {
    public var name: String
    public var description: String
    /// JSON Schema
    public var parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

/// 工具清單外面多包一層 `functionDeclarations`
public struct GeminiTool: Encodable, Sendable, Hashable {
    public var functionDeclarations: [GeminiFunctionDeclaration]

    public init(functionDeclarations: [GeminiFunctionDeclaration]) {
        self.functionDeclarations = functionDeclarations
    }
}

public struct GeminiThinkingConfig: Encodable, Sendable, Hashable {
    /// true 才會回推理摘要（thought: true 的 part）
    public var includeThoughts: Bool?
    /// 推理強度，例如 low / medium / high；nil 不送，交給模型預設
    public var thinkingLevel: String?

    public init(includeThoughts: Bool? = nil, thinkingLevel: String? = nil) {
        self.includeThoughts = includeThoughts
        self.thinkingLevel = thinkingLevel
    }
}

public struct GeminiGenerationConfig: Encodable, Sendable, Hashable {
    public var maxOutputTokens: Int?
    public var thinkingConfig: GeminiThinkingConfig?

    public init(maxOutputTokens: Int? = nil, thinkingConfig: GeminiThinkingConfig? = nil) {
        self.maxOutputTokens = maxOutputTokens
        self.thinkingConfig = thinkingConfig
    }
}

/// 請求。模型名稱不在這裡，在網址上。
public struct GeminiRequest: Encodable, Sendable {
    public var contents: [GeminiContent]
    public var systemInstruction: GeminiContent?
    /// 沒有工具時整個欄位不送
    public var tools: [GeminiTool]?
    public var generationConfig: GeminiGenerationConfig?

    public init(
        contents: [GeminiContent], systemInstruction: GeminiContent? = nil, tools: [GeminiTool]? = nil,
        generationConfig: GeminiGenerationConfig? = nil,
    ) {
        self.contents = contents
        self.systemInstruction = systemInstruction
        self.tools = tools
        self.generationConfig = generationConfig
    }
}

/// 回應裡的一個 part。依有哪個欄位區分：文字、推理摘要（thought: true）、工具呼叫。
/// `thoughtSignature` 不是獨立的 part，是附在某個 part 上的欄位。
public struct GeminiPart: Decodable, Sendable, Hashable {
    public var text: String?
    public var thought: Bool?
    public var thoughtSignature: String?
    public var functionCall: FunctionCall?

    public struct FunctionCall: Decodable, Sendable, Hashable {
        public var name: String
        /// 參數是物件
        public var args: JSONValue?
        /// 新模型才有。舊版只靠名稱對應工具結果
        public var id: String?
    }
}

public struct GeminiCandidate: Decodable, Sendable {
    public var parts: [GeminiPart]
    /// 每個 part 收到時的原文，`rawParts[i]` 對應 `parts[i]`
    public var rawParts: [JSONValue]
    /// STOP、MAX_TOKENS、SAFETY… 呼叫工具時也是 STOP
    public var finishReason: String?

    /// part 先解成原文，再從原文解成型別，兩份才保證一一對應
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let content = try container.decodeIfPresent(JSONValue.self, forKey: .content)
        rawParts = content?["parts"]?.arrayValue ?? []
        parts = try rawParts.map { try $0.decode(as: GeminiPart.self) }
        finishReason = try container.decodeIfPresent(String.self, forKey: .finishReason)
    }

    enum CodingKeys: String, CodingKey {
        case content, finishReason
    }
}

public struct GeminiUsage: Decodable, Sendable, Hashable {
    /// 送進去的總量，含快取命中的部分
    public var promptTokenCount: Int?
    /// 回答的 token，**不含**推理
    public var candidatesTokenCount: Int?
    /// 推理的 token，另外算
    public var thoughtsTokenCount: Int?
    /// 命中快取的部分
    public var cachedContentTokenCount: Int?

    public init(
        promptTokenCount: Int? = nil, candidatesTokenCount: Int? = nil, thoughtsTokenCount: Int? = nil,
        cachedContentTokenCount: Int? = nil,
    ) {
        self.promptTokenCount = promptTokenCount
        self.candidatesTokenCount = candidatesTokenCount
        self.thoughtsTokenCount = thoughtsTokenCount
        self.cachedContentTokenCount = cachedContentTokenCount
    }
}

public struct GeminiResponse: Decodable, Sendable {
    public var candidates: [GeminiCandidate]
    public var usageMetadata: GeminiUsage?

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        candidates = try container.decodeIfPresent([GeminiCandidate].self, forKey: .candidates) ?? []
        usageMetadata = try container.decodeIfPresent(GeminiUsage.self, forKey: .usageMetadata)
    }

    enum CodingKeys: String, CodingKey {
        case candidates, usageMetadata
    }
}
