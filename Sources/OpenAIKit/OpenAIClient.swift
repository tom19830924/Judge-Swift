import Foundation
import Foundry
import HTTPKit

/// OpenAI Responses API（POST /v1/responses）的用戶端。相容這個格式的閘道（mixroute）也能用。
/// 這是一個獨立的 SDK：不認識任何代理人的概念，換個專案也能直接用。
public struct OpenAIClient: Sendable {
    public let model: String
    public let baseURL: String
    let apiKey: String
    let maxOutputTokens: Int
    let client: JSONClient
    /// 推論可能很久，逾時放寬
    let timeout: TimeInterval

    public init(
        baseURL: String,
        apiKey: String,
        model: String,
        maxOutputTokens: Int = 16_000,
        timeout: TimeInterval = 600,
        transport: any HTTPTransport = URLSessionTransport(),
        retry: RetryPolicy = .default,
    ) {
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.apiKey = apiKey
        self.model = model
        self.maxOutputTokens = maxOutputTokens
        self.timeout = timeout
        self.client = JSONClient(transport: transport, retry: retry)
    }

    public func send(_ request: OpenAIRequest) async throws -> OpenAIResponse {
        guard let url = URL(string: "\(baseURL)/v1/responses") else {
            throw HTTPError.transport(message: "網址組不出來：\(baseURL)")
        }
        let httpRequest = HTTPRequest(
            method: "POST",
            url: url,
            headers: ["authorization": "Bearer \(apiKey)", "content-type": "application/json"],
            body: try JSONClient.jsonBody(request),
            timeout: timeout,
        )
        do {
            return try await client.send(httpRequest)
        } catch HTTPError.status(let code, let detail) where code == 400 && Self.isContextTooLong(detail) {
            throw OpenAIError.contextTooLong(detail: detail)
        }
    }

    /// 用這個用戶端的 model 和輸出上限組一個請求。
    /// 不讓服務商存對話（store: false）：每次都送完整歷史，換模型時才接得回來；
    /// 也因此要 include 加密推理，下一次才送得回去。
    public func makeRequest(
        instructions: String, input: [JSONValue], tools: [OpenAITool] = [], reasoning: OpenAIReasoning? = nil,
    ) -> OpenAIRequest {
        OpenAIRequest(
            model: model, instructions: instructions, input: input, tools: tools.isEmpty ? nil : tools,
            reasoning: reasoning, include: ["reasoning.encrypted_content"], store: false,
            maxOutputTokens: maxOutputTokens)
    }

    /// 從 400 的錯誤內容判斷是不是上下文超長
    public static func isContextTooLong(_ detail: String) -> Bool {
        let patterns = ["context_length_exceeded", "context length", "context window", "maximum context"]
        let text = detail.lowercased()
        return patterns.contains { text.contains($0) }
    }
}

public enum OpenAIError: DescribedError {
    /// 送進去的內容超過模型的上下文上限
    case contextTooLong(detail: String)

    public var message: String {
        switch self {
        case .contextTooLong(let detail): return "超過模型的上下文上限：\(detail)"
        }
    }
}
