import Foundation
import Foundry

/// 一則對話訊息。第一版只有純文字，之後要支援工具呼叫時再擴充成多個 block。
public struct Message: Sendable, Hashable, Codable {
    public enum Role: String, Sendable, Codable {
        case user
        case assistant
    }

    public var role: Role
    public var text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }

    public static func user(_ text: String) -> Message { Message(role: .user, text: text) }
    public static func assistant(_ text: String) -> Message { Message(role: .assistant, text: text) }
}

/// 模型為什麼停下來。rawValue 之外的字串都歸到 other，原始字串留在 ModelResponse.rawStopReason。
public enum StopReason: String, Sendable, Hashable {
    case end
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
}

public struct ModelRequest: Sendable {
    public var system: String
    public var messages: [Message]

    public init(system: String, messages: [Message]) {
        self.system = system
        self.messages = messages
    }
}

public struct ModelResponse: Sendable {
    public var text: String
    public var stopReason: StopReason
    /// 服務商回傳的原始字串（stopReason 只是歸類），空回應時才查得出真正原因
    public var rawStopReason: String?
    public var usage: Usage?

    public init(text: String, stopReason: StopReason, rawStopReason: String? = nil, usage: Usage? = nil) {
        self.text = text
        self.stopReason = stopReason
        self.rawStopReason = rawStopReason
        self.usage = usage
    }
}

/// 模型服務商。取消（Task cancellation）時要盡快放棄。
public protocol ModelClient: Sendable {
    /// 模型名稱，顯示和記錄用
    var model: String { get }
    func complete(_ request: ModelRequest) async throws -> ModelResponse
}
