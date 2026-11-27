import Foundation
import JudgeCore
import JudgeNet

/// Anthropic Messages API 格式的用戶端。凡是相容這個格式的服務商（含 mixroute 這類閘道）都能共用。
public struct AnthropicClient: ModelClient {
    public let model: String
    let apiKey: String
    let baseUrl: String
    let maxTokens: Int
    /// 是否標記 prompt caching 斷點
    let promptCache: Bool
    let client: JSONClient

    public init(
        baseUrl: String,
        apiKey: String,
        model: String,
        maxTokens: Int = 16_000,
        promptCache: Bool = true,
        transport: any HTTPTransport = URLSessionTransport(),
        retry: RetryPolicy = .default,
    ) {
        self.baseUrl = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
        self.apiKey = apiKey
        self.model = model
        self.maxTokens = maxTokens
        self.promptCache = promptCache
        self.client = JSONClient(transport: transport, retry: retry)
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        guard let url = URL(string: "\(baseUrl)/v1/messages") else {
            throw HTTPError.transport(message: "模型 API 網址組不出來：\(baseUrl)")
        }
        let body = Self.wireRequest(
            request, model: model, maxTokens: maxTokens, promptCache: promptCache)
        let httpRequest = HTTPRequest(
            method: "POST",
            url: url,
            headers: [
                "x-api-key": apiKey,
                "anthropic-version": "2023-06-01",
                "content-type": "application/json",
            ],
            body: try JSONClient.jsonBody(body),
            // 推論可能很久，逾時放寬到 10 分鐘
            timeout: 600,
        )
        do {
            let wire: WireResponse = try await client.send(httpRequest)
            return Self.response(from: wire)
        } catch HTTPError.status(let code, let detail) where code == 400 && isContextTooLong(detail) {
            throw ModelError.contextTooLong(detail: detail)
        }
    }

    /// 組出送給 API 的內容。
    /// 快取斷點標在 system 和最後兩則用戶訊息：最後一則讓下一次請求讀得到整段對話，
    /// 倒數第二則是上一次請求的結尾，確保這次一定命中上次寫入的快取。
    static func wireRequest(
        _ request: ModelRequest, model: String, maxTokens: Int, promptCache: Bool,
    ) -> WireRequest {
        let marker = WireContentBlock.CacheControl()
        let userIndexes = request.messages.indices.filter { request.messages[$0].role == .user }
        let marked = Set(promptCache ? userIndexes.suffix(2) : [])
        let messages = request.messages.enumerated().map { index, message in
            WireMessage(
                role: message.role.rawValue,
                content: [
                    WireContentBlock(
                        type: "text", text: message.text,
                        cacheControl: marked.contains(index) ? marker : nil)
                ],
            )
        }
        return WireRequest(
            model: model,
            maxTokens: maxTokens,
            system: [
                WireSystemBlock(text: request.system, cacheControl: promptCache ? marker : nil)
            ],
            messages: messages,
        )
    }

    static func response(from wire: WireResponse) -> ModelResponse {
        let text = wire.content.filter { $0.type == "text" }.compactMap(\.text).joined()
        return ModelResponse(
            text: text,
            stopReason: stopReason(from: wire.stopReason),
            rawStopReason: wire.stopReason,
            usage: usage(from: wire.usage),
        )
    }

    static func stopReason(from raw: String?) -> StopReason {
        switch raw {
        case "end_turn", "stop_sequence": return .end
        case "max_tokens": return .maxTokens
        default: return .other
        }
    }

    /// 用了快取的話，input_tokens 只算沒命中快取的部分，三個加起來才是這次送進去的總量
    static func usage(from wire: WireUsage?) -> Usage? {
        guard let wire, let input = wire.inputTokens else { return nil }
        let write = wire.cacheCreationInputTokens ?? 0
        let read = wire.cacheReadInputTokens ?? 0
        return Usage(
            inputTokens: input + write + read,
            outputTokens: wire.outputTokens ?? 0,
            cacheWriteTokens: write,
            cacheReadTokens: read,
        )
    }
}

public enum ModelError: Error, CustomStringConvertible {
    /// 對話超過模型的上下文上限，API 拒絕了
    case contextTooLong(detail: String)

    public var description: String {
        switch self {
        case .contextTooLong(let detail): return "對話超過模型的上下文上限：\(detail)"
        }
    }
}

/// 從 400 的錯誤內容判斷是不是上下文超長
public func isContextTooLong(_ detail: String) -> Bool {
    let patterns = [
        "prompt is too long", "context length", "context window", "too many tokens",
        "too many input tokens", "maximum context",
    ]
    let text = detail.lowercased()
    return patterns.contains { text.contains($0) }
}
