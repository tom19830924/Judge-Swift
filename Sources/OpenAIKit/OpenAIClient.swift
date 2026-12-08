import Foundation
import Foundry
import HTTPKit

/// 怎麼證明身分
public enum OpenAIAuthorization: Sendable {
    /// API key，打 `/v1/responses`
    case apiKey(String)
    /// ChatGPT 訂閱（OAuth 登入），打 Codex 的 `/codex/responses`。
    /// 每次請求都向它要目前的 token；參數是 true 時代表剛被拒絕（401），要換新的
    case chatGPT(@Sendable (_ forceRefresh: Bool) async throws -> ChatGPTTokens)
}

/// OpenAI Responses API 的用戶端。相容這個格式的閘道（mixroute）和 ChatGPT 訂閱都能用。
/// 這是一個獨立的 SDK：不認識任何代理人的概念，換個專案也能直接用。
public struct OpenAIClient: Sendable {
    public let model: String
    public let baseURL: String
    let authorization: OpenAIAuthorization
    let maxOutputTokens: Int
    let client: JSONClient
    /// 推論可能很久，逾時放寬
    let timeout: TimeInterval

    /// ChatGPT 訂閱的預設網址
    public static let chatGPTBaseURL = "https://chatgpt.com/backend-api"

    public init(
        baseURL: String,
        authorization: OpenAIAuthorization,
        model: String,
        maxOutputTokens: Int = 16_000,
        timeout: TimeInterval = 600,
        transport: any HTTPTransport = URLSessionTransport(),
        retry: RetryPolicy = .default,
    ) {
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.authorization = authorization
        self.model = model
        self.maxOutputTokens = maxOutputTokens
        self.timeout = timeout
        self.client = JSONClient(transport: transport, retry: retry)
    }

    /// 用 API key 的簡便寫法
    public init(
        baseURL: String,
        apiKey: String,
        model: String,
        maxOutputTokens: Int = 16_000,
        timeout: TimeInterval = 600,
        transport: any HTTPTransport = URLSessionTransport(),
        retry: RetryPolicy = .default,
    ) {
        self.init(
            baseURL: baseURL, authorization: .apiKey(apiKey), model: model, maxOutputTokens: maxOutputTokens,
            timeout: timeout, transport: transport, retry: retry)
    }

    public func send(_ request: OpenAIRequest) async throws -> OpenAIResponse {
        do {
            switch authorization {
            case .apiKey(let key):
                return try await client.send(
                    try httpRequest(
                        path: "/v1/responses", body: request,
                        headers: ["authorization": "Bearer \(key)", "content-type": "application/json"]))
            case .chatGPT(let credential):
                return try await sendChatGPT(request, credential: credential)
            }
        } catch HTTPError.status(let code, let detail) where code == 400 && Self.isContextTooLong(detail) {
            throw OpenAIError.contextTooLong(detail: detail)
        } catch HTTPError.status(let code, let detail) where code == 429 && Self.isUsageLimit(detail) {
            throw OpenAIError.usageLimit(detail: detail)
        }
    }

    /// ChatGPT 訂閱只接受串流，回來的是一串事件，收完再組成回覆。
    /// 401 代表 token 被拒絕（可能剛過期，或在別處重新登入過），換一次新的再試，還是不行才報錯
    func sendChatGPT(
        _ request: OpenAIRequest, credential: @Sendable (Bool) async throws -> ChatGPTTokens,
    ) async throws -> OpenAIResponse {
        var streaming = request
        streaming.stream = true
        var tokens = try await credential(false)
        for attempt in 1...2 {
            let http = try httpRequest(
                path: "/codex/responses", body: streaming,
                headers: [
                    "authorization": "Bearer \(tokens.accessToken)",
                    "chatgpt-account-id": tokens.accountID,
                    "openai-beta": "responses=experimental",
                    "originator": "judge",
                    "accept": "text/event-stream",
                    "content-type": "application/json",
                ])
            do {
                return try OpenAIStream.response(from: try await client.sendRaw(http).body)
            } catch HTTPError.status(let code, _) where code == 401 && attempt == 1 {
                tokens = try await credential(true)
            }
        }
        // 走不到這裡：第二次失敗會直接丟出去
        throw OpenAIError.streamFailed(detail: "重試之後還是沒有回覆")
    }

    func httpRequest(path: String, body: OpenAIRequest, headers: [String: String]) throws -> HTTPRequest {
        guard let url = URL(string: baseURL + path) else {
            throw HTTPError.transport(message: "網址組不出來：\(baseURL)")
        }
        return HTTPRequest(
            method: "POST", url: url, headers: headers, body: try JSONClient.jsonBody(body), timeout: timeout)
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

    /// 429 裡分得出「訂閱額度用完」：那種重試也沒用，要等額度重置
    public static func isUsageLimit(_ detail: String) -> Bool {
        let text = detail.lowercased()
        return text.contains("usage_limit_reached") || text.contains("usage_not_included")
    }
}

public enum OpenAIError: DescribedError {
    /// 送進去的內容超過模型的上下文上限
    case contextTooLong(detail: String)
    /// ChatGPT 訂閱的額度用完了
    case usageLimit(detail: String)
    /// 串流裡回報失敗，或串流沒有完整的回覆
    case streamFailed(detail: String)

    public var message: String {
        switch self {
        case .contextTooLong(let detail): return "超過模型的上下文上限：\(detail)"
        case .usageLimit(let detail): return "ChatGPT 訂閱的額度用完了，要等額度重置：\(detail)"
        case .streamFailed(let detail): return "模型回覆失敗：\(detail)"
        }
    }
}
