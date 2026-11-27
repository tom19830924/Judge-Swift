import Foundation

/// 送 JSON、收 JSON 的用戶端。負責編碼、解碼、錯誤轉換和重試，不認識任何服務商的細節。
public struct JSONClient: Sendable {
    public let transport: any HTTPTransport
    public let retry: RetryPolicy

    public init(transport: any HTTPTransport = URLSessionTransport(), retry: RetryPolicy = .default) {
        self.transport = transport
        self.retry = retry
    }

    /// 送出請求並把回應解成 Value。2xx 以外會丟 HTTPError.status，由呼叫端判斷要不要特別處理。
    public func send<Value: Decodable>(
        _ request: HTTPRequest, as type: Value.Type = Value.self
    ) async throws -> Value {
        let response = try await sendRaw(request)
        do {
            return try JSONDecoder().decode(Value.self, from: response.body)
        } catch {
            throw HTTPError.decoding(message: "\(error)；內容：\(response.text(max: 200))")
        }
    }

    /// 送出請求，只確認狀態碼，不解析內容
    @discardableResult
    public func sendRaw(_ request: HTTPRequest) async throws -> HTTPResponse {
        var attempt = 1
        while true {
            let response: HTTPResponse
            do {
                response = try await transport.send(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if (error as? URLError)?.code == .cancelled { throw CancellationError() }
                guard attempt < retry.maxAttempts else { throw HTTPError.transport(message: "\(error)") }
                try await retry.wait(attempt: attempt)
                attempt += 1
                continue
            }

            if response.isSuccess { return response }
            guard retry.isRetryable(status: response.status), attempt < retry.maxAttempts else {
                throw HTTPError.status(code: response.status, body: response.text())
            }
            try await retry.wait(attempt: attempt)
            attempt += 1
        }
    }

    /// 組一個 POST JSON 的請求
    public static func jsonBody(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
}

/// 重試規則：429 和 5xx 這類暫時性失敗才重試，4xx 直接報錯
public struct RetryPolicy: Sendable {
    public var maxAttempts: Int
    /// 第 n 次失敗後等 baseDelay * 2^n 秒
    public var baseDelay: Duration

    public init(maxAttempts: Int = 3, baseDelay: Duration = .seconds(1)) {
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
    }

    public static let `default` = RetryPolicy()
    /// 測試用：失敗就直接報錯，不等待
    public static let none = RetryPolicy(maxAttempts: 1, baseDelay: .zero)

    public func isRetryable(status: Int) -> Bool {
        status == 408 || status == 429 || status >= 500
    }

    func wait(attempt: Int) async throws {
        guard baseDelay > .zero else { return }
        try await Task.sleep(for: baseDelay * Double(1 << attempt))
    }
}
