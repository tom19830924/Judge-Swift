import Foundation
import Foundry

/// 訊息裡的一塊內容。有了工具之後，一則訊息可能同時有文字和工具呼叫，所以用 block 陣列表示。
///
/// 編碼格式是自己寫的，不用編譯器合成的那套。合成出來的是 `{"text":{"_0":"…"}}`，
/// `_0` 是 associated value 的位置代號，改個參數標籤或多加一個欄位就換一個名字，
/// 資料庫裡的舊紀錄立刻解不開。這裡改成每塊都帶 `type` 標籤、欄位名自己定，
/// 格式從此與 enum 的寫法脫鉤。
public enum ContentBlock: Sendable, Hashable {
    case text(String)
    case toolCall(ToolCall)
    case toolResult(ToolResult)
    case reasoning(Reasoning)
}

extension ContentBlock: Codable {
    /// 每一塊的 `type` 值。用 snake_case，跟各家服務商的習慣一致。
    enum Kind: String, Codable {
        case text
        case toolCall = "tool_call"
        case toolResult = "tool_result"
        case reasoning
    }

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case id
        case name
        case input
        case callID = "call_id"
        case content
        case isError = "is_error"
        case provider
        case state
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text):
            try container.encode(Kind.text, forKey: .type)
            try container.encode(text, forKey: .text)
        case .toolCall(let call):
            try container.encode(Kind.toolCall, forKey: .type)
            try container.encode(call.id, forKey: .id)
            try container.encode(call.name, forKey: .name)
            try container.encode(call.input, forKey: .input)
        case .toolResult(let result):
            try container.encode(Kind.toolResult, forKey: .type)
            try container.encode(result.callID, forKey: .callID)
            try container.encode(result.content, forKey: .content)
            try container.encode(result.isError, forKey: .isError)
        case .reasoning(let reasoning):
            try container.encode(Kind.reasoning, forKey: .type)
            try container.encode(reasoning.provider, forKey: .provider)
            try container.encode(reasoning.text, forKey: .text)
            try container.encode(reasoning.state, forKey: .state)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .text:
            self = .text(try container.decode(String.self, forKey: .text))
        case .toolCall:
            self = .toolCall(
                ToolCall(
                    id: try container.decode(String.self, forKey: .id),
                    name: try container.decode(String.self, forKey: .name),
                    // 沒有參數的工具呼叫可以整個省略 input
                    input: try container.decodeIfPresent([String: JSONValue].self, forKey: .input) ?? [:]))
        case .toolResult:
            self = .toolResult(
                ToolResult(
                    callID: try container.decode(String.self, forKey: .callID),
                    content: try container.decode(String.self, forKey: .content),
                    isError: try container.decodeIfPresent(Bool.self, forKey: .isError) ?? false))
        case .reasoning:
            self = .reasoning(
                Reasoning(
                    provider: try container.decode(String.self, forKey: .provider),
                    text: try container.decodeIfPresent(String.self, forKey: .text) ?? "",
                    state: try container.decodeIfPresent([String: JSONValue].self, forKey: .state) ?? [:]))
        }
    }
}

/// 模型在正式回答前產生的一段推理。各家叫法不同（Anthropic 叫 thinking、
/// OpenAI 叫 reasoning），共通點是：有一段看得見的文字，外加一包只有那家認得的狀態。
///
/// 為什麼要留著它：還在工具迴圈中的那一輪，推理必須原樣送回去，否則 API 會拒絕整個請求
/// （Anthropic 的 signature 驗的就是那段文字，改一個字都不行）。
/// 輪次結束之後就沒有用了，服務商會自己忽略。
public struct Reasoning: Sendable, Hashable, Codable {
    /// 哪一家產的。換服務商或換 gateway 之後，對不上的就整塊濾掉——
    /// 把 Anthropic 的簽章送給別家只會換來一個 400。
    public var provider: String
    /// 看得見的推理文字
    public var text: String
    /// 那家要求原樣帶回的不透明資料（Anthropic 是 signature）。我們不解讀內容。
    public var state: [String: JSONValue]

    public init(provider: String, text: String, state: [String: JSONValue] = [:]) {
        self.provider = provider
        self.text = text
        self.state = state
    }
}

/// 模型要求執行的一次工具呼叫。id 由模型給，用來把結果配回去。
public struct ToolCall: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var input: [String: JSONValue]

    public init(id: String, name: String, input: [String: JSONValue] = [:]) {
        self.id = id
        self.name = name
        self.input = input
    }
}

/// 一次工具呼叫的結果。失敗也要回傳（isError），模型才知道出了什麼事、能改用別的做法。
public struct ToolResult: Sendable, Hashable, Codable {
    /// 對應的 ``ToolCall/id``
    public var callID: String
    public var content: String
    public var isError: Bool

    public init(callID: String, content: String, isError: Bool = false) {
        self.callID = callID
        self.content = content
        self.isError = isError
    }
}

/// 一則對話訊息。工具結果掛在 user 角色上，這是 Messages API 的規定。
public struct Message: Sendable, Hashable, Codable {
    public enum Role: String, Sendable, Codable {
        case user
        case assistant
    }

    public var role: Role
    public var content: [ContentBlock]

    public init(role: Role, content: [ContentBlock]) {
        self.role = role
        self.content = content
    }

    public static func user(_ text: String) -> Message {
        Message(role: .user, content: [.text(text)])
    }

    public static func assistant(_ text: String) -> Message {
        Message(role: .assistant, content: [.text(text)])
    }

    /// 一輪工具執行的結果合成一則訊息，順序要跟當初的呼叫一致
    public static func toolResults(_ results: [ToolResult]) -> Message {
        Message(role: .user, content: results.map { .toolResult($0) })
    }

    /// 所有文字塊接起來
    public var text: String {
        content.compactMap { if case .text(let text) = $0 { return text } else { return nil } }.joined()
    }

    public var toolCalls: [ToolCall] {
        content.compactMap { if case .toolCall(let call) = $0 { return call } else { return nil } }
    }

    /// 用戶自己打的訊息（不是工具結果）。裁切歷史時，對話只能從這種訊息開始。
    public var isUserText: Bool {
        role == .user && !content.contains { if case .toolResult = $0 { return true } else { return false } }
    }
}

/// 模型為什麼停下來。rawValue 之外的字串都歸到 other，原始字串留在 ModelResponse.rawStopReason。
public enum StopReason: String, Sendable, Hashable {
    case end
    case toolUse
    case maxTokens
    case other
}

/// 這次請求用掉多少 token。服務商沒回報就是 nil。
/// inputTokens 已包含快取讀寫的部分，就是這次送進去的總量。
public struct Usage: Sendable, Hashable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheWriteTokens: Int
    public var cacheReadTokens: Int

    public init(inputTokens: Int, outputTokens: Int, cacheWriteTokens: Int = 0, cacheReadTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.cacheReadTokens = cacheReadTokens
    }

    /// 這次實際新算的量（輸入扣掉快取讀，再加上輸出），用來看快取有沒有在省錢
    public var uncachedTokens: Int { inputTokens - cacheReadTokens + outputTokens }

    /// 寫進 log 的用量欄位。數字靠右補到固定寬度，連續幾步的 log 才會垂直對齊。
    /// 最後補上「新」，免得還要自己把輸入扣掉快取再加輸出。
    public var summary: String {
        "輸入 \("\(inputTokens)".paddedLeft(to: 6))  快取 \("\(cacheReadTokens)".paddedLeft(to: 6))"
            + "  輸出 \("\(outputTokens)".paddedLeft(to: 5))  新 \("\(uncachedTokens)".paddedLeft(to: 6))"
    }
}

public struct ModelRequest: Sendable {
    public var system: String
    public var messages: [Message]
    /// 這次允許模型使用的工具。空的就是不給工具。
    public var tools: [ToolSpec]
    /// 這次的內容值不值得寫進 prompt cache。
    ///
    /// 對話本身要（下一步會再送一次同樣的前綴），但旁路的一次性請求不要——
    /// 例如取名：問答都不寫進對話紀錄，寫進去的快取永遠不會被讀到，卻要付寫入的溢價。
    /// 判斷「是不是一次性」的只有發出請求的那一端，服務商的轉接器不該自己猜。
    public var cachePrompt: Bool

    public init(
        system: String, messages: [Message], tools: [ToolSpec] = [], cachePrompt: Bool = true,
    ) {
        self.system = system
        self.messages = messages
        self.tools = tools
        self.cachePrompt = cachePrompt
    }
}

public struct ModelResponse: Sendable {
    /// 模型這一輪產生的內容，只會有文字和工具呼叫
    public var content: [ContentBlock]
    public var stopReason: StopReason
    /// 服務商回傳的原始字串（stopReason 只是歸類），空回應時才查得出真正原因
    public var rawStopReason: String?
    public var usage: Usage?

    public init(
        content: [ContentBlock], stopReason: StopReason, rawStopReason: String? = nil,
        usage: Usage? = nil,
    ) {
        self.content = content
        self.stopReason = stopReason
        self.rawStopReason = rawStopReason
        self.usage = usage
    }

    public init(text: String, stopReason: StopReason, rawStopReason: String? = nil, usage: Usage? = nil) {
        self.init(
            content: text.isEmpty ? [] : [.text(text)], stopReason: stopReason,
            rawStopReason: rawStopReason, usage: usage)
    }

    /// 所有文字塊接起來
    public var text: String {
        content.compactMap { if case .text(let text) = $0 { return text } else { return nil } }.joined()
    }

    public var toolCalls: [ToolCall] {
        content.compactMap { if case .toolCall(let call) = $0 { return call } else { return nil } }
    }
}

/// 模型服務商。取消（Task cancellation）時要盡快放棄。
public protocol ModelClient: Sendable {
    /// 模型名稱，顯示和記錄用
    var model: String { get }
    func complete(_ request: ModelRequest) async throws -> ModelResponse
}
