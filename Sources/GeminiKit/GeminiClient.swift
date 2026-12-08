import Foundation
import Foundry
import HTTPKit

/// Gemini 原生 API（POST models/{model}:generateContent）的用戶端。相容的閘道（mixroute）也能用。
/// 這是一個獨立的 SDK：不認識任何代理人的概念，換個專案也能直接用。
///
/// 路徑版本用 `/v1`：mixroute 的 `/v1beta` 會回憑證錯誤（2026-12-08 實測），
/// Google 官方文件寫的是 `/v1beta`。之後要接官方時再讓版本可以設定。
public struct GeminiClient: Sendable {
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

    public func send(_ request: GeminiRequest) async throws -> GeminiResponse {
        // 模型名稱放在路徑上，要編碼：名稱裡可能有路徑不允許的字元
        let name = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
        guard let url = URL(string: "\(baseURL)/v1/models/\(name):generateContent") else {
            throw HTTPError.transport(message: "網址組不出來：\(baseURL)")
        }
        let httpRequest = HTTPRequest(
            method: "POST",
            url: url,
            // Gemini 的 API key 不是 Bearer，放在這個標頭
            headers: ["x-goog-api-key": apiKey, "content-type": "application/json"],
            body: try JSONClient.jsonBody(request),
            timeout: timeout,
        )
        do {
            return try await client.send(httpRequest)
        } catch HTTPError.status(let code, let detail) where code == 400 && Self.isContextTooLong(detail) {
            throw GeminiError.contextTooLong(detail: detail)
        }
    }

    /// 用這個用戶端的輸出上限組一個請求
    public func makeRequest(
        system: String, contents: [GeminiContent], tools: [GeminiFunctionDeclaration] = [],
        thinking: GeminiThinkingConfig? = nil,
    ) -> GeminiRequest {
        GeminiRequest(
            contents: contents,
            systemInstruction: GeminiContent(role: nil, parts: [["text": .string(system)]]),
            tools: tools.isEmpty ? nil : [GeminiTool(functionDeclarations: tools)],
            generationConfig: GeminiGenerationConfig(
                maxOutputTokens: maxOutputTokens, thinkingConfig: thinking))
    }

    /// 從 400 的錯誤內容判斷是不是上下文超長
    public static func isContextTooLong(_ detail: String) -> Bool {
        let patterns = [
            "exceeds the maximum number of tokens", "input token count", "context window", "too long",
        ]
        let text = detail.lowercased()
        return patterns.contains { text.contains($0) }
    }
}

public enum GeminiError: DescribedError {
    /// 送進去的內容超過模型的上下文上限
    case contextTooLong(detail: String)

    public var message: String {
        switch self {
        case .contextTooLong(let detail): return "超過模型的上下文上限：\(detail)"
        }
    }
}
