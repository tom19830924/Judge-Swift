import Foundation
import Foundry

/// 一個工具的對外描述：模型看到的就是這些，用來決定要不要呼叫、怎麼填參數。
public struct ToolSpec: Sendable, Hashable, Codable {
    public var name: String
    public var description: String
    /// JSON Schema，描述 input 的形狀
    public var inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }

    /// 參數都是必填字串時的簡便寫法：欄位名稱對說明，順序決定 required 的順序
    public static func objectSchema(_ properties: KeyValuePairs<String, String>) -> JSONValue {
        var fields: [String: JSONValue] = [:]
        for (name, description) in properties {
            fields[name] = ["type": "string", "description": .string(description)]
        }
        return [
            "type": "object",
            "properties": .object(fields),
            "required": .array(properties.map { .string($0.key) }),
        ]
    }
}

/// 執行工具時的環境。工具不直接碰 ``Channel``：之後要加核准、問用戶，都從這裡長出來，
/// 工具本身不用認識通訊軟體。
public struct ToolContext: Sendable {
    /// 哪個聊天室叫的
    public var chatID: String
    public var logger: Logger
    /// 把問題連同選項送給用戶。實作由 Agent 注入；沒注入時呼叫會失敗，
    /// 這樣單獨跑工具的測試不需要準備通訊軟體。
    public var ask: @Sendable (_ text: String, _ options: [String]) async throws -> Void

    public init(
        chatID: String, logger: Logger = .standard,
        ask: @escaping @Sendable (String, [String]) async throws -> Void = { _, _ in
            throw ToolError.failed("現在沒辦法問用戶問題")
        },
    ) {
        self.chatID = chatID
        self.logger = logger
        self.ask = ask
    }
}

/// 模型可以呼叫的一件事。丟出錯誤代表這次呼叫失敗，訊息會回給模型，讓它換個做法。
/// 被取消（Task cancellation）時要盡快停下來。
public protocol Tool: Sendable {
    var spec: ToolSpec { get }
    func run(input: [String: JSONValue], context: ToolContext) async throws -> String
    /// log 裡附在工具名稱後面的一句話，讓人一眼看出這次要做什麼（讀哪個檔、跑哪個指令）。
    /// 預設不顯示，由各工具自己決定要露出哪個參數。
    func summary(input: [String: JSONValue]) -> String?
    /// 手機上的進度訊息用的更短版本，只有一行的空間。預設跟 ``summary(input:)`` 一樣。
    func briefSummary(input: [String: JSONValue]) -> String?
    /// 這個工具跑完就結束這一輪推論，不再追問模型。
    /// 用在把球交還給用戶的工具（例如 ask）：問完就該等回答，繼續問模型只會讓它自言自語。
    var endsTurn: Bool { get }
}

extension Tool {
    public var name: String { spec.name }
    public func summary(input: [String: JSONValue]) -> String? { nil }
    public func briefSummary(input: [String: JSONValue]) -> String? { summary(input: input) }
    public var endsTurn: Bool { false }
}

/// 工具執行時的錯誤。訊息會原樣回給模型，所以要寫清楚哪裡不對。
public enum ToolError: DescribedError {
    case unknownTool(name: String)
    case invalidArgument(name: String, reason: String)
    case failed(String)

    public var message: String {
        switch self {
        case .unknownTool(let name): return "沒有這個工具：\(name)"
        case .invalidArgument(let name, let reason): return "參數 \(name) \(reason)"
        case .failed(let detail): return detail
        }
    }
}

extension [String: JSONValue] {
    /// 取出必填的字串參數
    /// - Throws: ``ToolError/invalidArgument(name:reason:)`` 如果缺少或型別不對
    public func requireString(_ key: String) throws -> String {
        guard let value = self[key]?.stringValue else {
            throw ToolError.invalidArgument(name: key, reason: "必須是字串")
        }
        return value
    }

    /// 取出選填的整數參數。沒給就用預設值，型別不對就報錯。
    /// - Throws: ``ToolError/invalidArgument(name:reason:)`` 如果型別不對
    public func optionalInt(_ key: String, default fallback: Int) throws -> Int {
        guard let value = self[key], value != .null else { return fallback }
        guard let number = value.intValue else {
            throw ToolError.invalidArgument(name: key, reason: "必須是數字")
        }
        return number
    }
}
