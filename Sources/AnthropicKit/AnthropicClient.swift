import Foundation
import Foundry
import HTTPKit

/// Anthropic Messages API 的用戶端。凡是相容這個格式的服務商（含 mixroute 這類閘道）都能用。
/// 這是一個獨立的 SDK：不認識任何代理人的概念，換個專案也能直接用。
public struct AnthropicClient: Sendable {
    public let model: String
    public let baseURL: String
    let apiKey: String
    let maxTokens: Int
    let client: JSONClient
    /// 推論可能很久，逾時放寬
    let timeout: TimeInterval

    public init(
        baseURL: String,
        apiKey: String,
        model: String,
        maxTokens: Int = 16_000,
        timeout: TimeInterval = 600,
        transport: any HTTPTransport = URLSessionTransport(),
        retry: RetryPolicy = .default,
    ) {
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.apiKey = apiKey
        self.model = model
        self.maxTokens = maxTokens
        self.timeout = timeout
        self.client = JSONClient(transport: transport, retry: retry)
    }

    /// POST /v1/messages
    public func send(_ request: AnthropicRequest) async throws -> AnthropicResponse {
        guard let url = URL(string: "\(baseURL)/v1/messages") else {
            throw HTTPError.transport(message: "網址組不出來：\(baseURL)")
        }
        let httpRequest = HTTPRequest(
            method: "POST",
            url: url,
            headers: [
                "x-api-key": apiKey,
                "anthropic-version": "2023-06-01",
                "content-type": "application/json",
            ],
            body: try JSONClient.jsonBody(request),
            timeout: timeout,
        )
        do {
            return try await client.send(httpRequest)
        } catch HTTPError.status(let code, let detail) where code == 400 && Self.isContextTooLong(detail) {
            throw AnthropicError.contextTooLong(detail: detail)
        }
    }

    /// 用這個用戶端的 model 和 maxTokens 組一個請求，省得每次都填
    public func makeRequest(
        system: [AnthropicContentBlock], messages: [AnthropicMessage], tools: [AnthropicTool] = [],
        thinking: AnthropicThinking? = nil, outputConfig: AnthropicOutputConfig? = nil,
    ) -> AnthropicRequest {
        AnthropicRequest(
            model: model, maxTokens: maxTokens, system: system, messages: messages,
            tools: tools.isEmpty ? nil : tools, thinking: thinking, outputConfig: outputConfig,
        )
    }

    /// 從 400 的錯誤內容判斷是不是上下文超長
    public static func isContextTooLong(_ detail: String) -> Bool {
        let patterns = [
            "prompt is too long", "context length", "context window", "too many tokens",
            "too many input tokens", "maximum context",
        ]
        let text = detail.lowercased()
        return patterns.contains { text.contains($0) }
    }
}

public enum AnthropicError: DescribedError {
    /// 送進去的內容超過模型的上下文上限
    case contextTooLong(detail: String)

    public var message: String {
        switch self {
        case .contextTooLong(let detail): return "超過模型的上下文上限：\(detail)"
        }
    }
}
