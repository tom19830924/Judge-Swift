import Foundation
import JudgeCore

/// 測試用的假通訊軟體：記下送出的訊息，可以餵入預先排好的來訊。
public actor FakeChannel: Channel {
    public private(set) var sent: [(chatId: String, text: String)] = []
    public private(set) var typingCount = 0
    private var incoming: [IncomingMessage]

    public init(incoming: [IncomingMessage] = []) {
        self.incoming = incoming
    }

    public func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws {
        for message in incoming { await onMessage(message) }
        incoming = []
    }

    public func send(chatId: String, text: String) async throws {
        sent.append((chatId, text))
    }

    public func typing(chatId: String) async throws {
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
