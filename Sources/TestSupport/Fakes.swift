import Foundation
import Foundry
import JudgeKit

/// 測試用的假通訊軟體：記下送出的訊息，可以餵入預先排好的來訊。
public actor FakeChannel: Channel {
    public private(set) var sent: [(chatID: String, text: String)] = []
    public private(set) var typingCount = 0
    private var incoming: [IncomingMessage]

    public init(incoming: [IncomingMessage] = []) {
        self.incoming = incoming
    }

    public func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws {
        for message in incoming { await onMessage(message) }
        incoming = []
    }

    public func send(chatID: String, text: String) async throws {
        sent.append((chatID, text))
    }

    public func typing(chatID: String) async throws {
        typingCount += 1
    }

    public var sentTexts: [String] { sent.map(\.text) }
}

/// 測試用的假模型：按照排好的結果依序回答，並記下收到的請求。
public actor FakeModel: ModelClient {
    public enum Reply: Sendable {
        case text(String)
        case response(ModelResponse)
        case failure(any Error)

        /// 要求呼叫一個工具
        public static func toolCall(
            id: String = "call-1", _ name: String, _ input: [String: JSONValue] = [:],
        ) -> Reply {
            .response(
                ModelResponse(
                    content: [.toolCall(ToolCall(id: id, name: name, input: input))],
                    stopReason: .toolUse, rawStopReason: "tool_use"))
        }
    }

    public nonisolated let model: String
    private var replies: [Reply]
    public private(set) var requests: [ModelRequest] = []

    public init(model: String = "fake-model", replies: [Reply]) {
        self.model = model
        self.replies = replies
    }

    public init(model: String = "fake-model", reply: String) {
        self.init(model: model, replies: [.text(reply)])
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        requests.append(request)
        guard !replies.isEmpty else {
            return ModelResponse(text: "（沒有預備的回應）", stopReason: .end)
        }
        switch replies.removeFirst() {
        case .text(let text): return ModelResponse(text: text, stopReason: .end)
        case .response(let response): return response
        case .failure(let error): throw error
        }
    }
}

/// 測試用的假工具：回傳排好的結果，並記下每次收到的參數。
public actor FakeTool: Tool {
    public enum Outcome: Sendable {
        case output(String)
        case failure(any Error)
    }

    public nonisolated let spec: ToolSpec
    private var outcomes: [Outcome]
    public private(set) var calls: [[String: JSONValue]] = []

    public init(name: String = "fake_tool", outcomes: [Outcome]) {
        self.spec = ToolSpec(
            name: name, description: "測試用的工具",
            inputSchema: ToolSpec.objectSchema(["value": "任意值"]))
        self.outcomes = outcomes
    }

    public init(name: String = "fake_tool", output: String = "做好了") {
        self.init(name: name, outcomes: [.output(output)])
    }

    /// log 會顯示這個，測試用來確認 Agent 有把工具自己的摘要印出來
    public nonisolated func summary(input: [String: JSONValue]) -> String? {
        input["value"]?.stringValue
    }

    public func run(input: [String: JSONValue], context: ToolContext) async throws -> String {
        calls.append(input)
        guard !outcomes.isEmpty else { return "做好了" }
        switch outcomes.removeFirst() {
        case .output(let text): return text
        case .failure(let error): throw error
        }
    }
}
