import Foundation

/// 一次 HTTP 請求。body 已經是編碼好的位元組，傳輸層不管內容是什麼。
public struct HTTPRequest: Sendable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    /// 這次請求最多等多久（秒）
    public var timeout: TimeInterval

    public init(
        method: String = "GET",
        url: URL,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 60,
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }

    public var isSuccess: Bool { (200..<300).contains(status) }

    /// 錯誤訊息用：把回應內容當文字看，過長就截掉
    public func text(max: Int = 500) -> String {
        let text = String(decoding: body, as: UTF8.self)
        return text.count > max ? String(text.prefix(max)) : text
    }
}

/// 真正送出請求的東西。測試時換成假的實作，就不用碰網路。
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}
