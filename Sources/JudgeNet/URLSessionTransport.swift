import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 用 URLSession 送請求。長輪詢會佔住連線，所以連線數上限不要設太小。
public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpMaximumConnectionsPerHost = 8
            // 逐次請求自己帶 timeout，這裡設大一點當保險
            configuration.timeoutIntervalForRequest = 660
            configuration.timeoutIntervalForResource = 660
            self.session = URLSession(configuration: configuration)
        }
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        urlRequest.timeoutInterval = request.timeout
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPError.transport(message: "回應不是 HTTP 回應")
        }
        return HTTPResponse(status: http.statusCode, body: data)
    }
}
