import Foundation
import Foundry
import JudgeCore
import HTTPKit

/// 測試用的假傳輸層：按照預先排好的回應依序回覆，並記下收到的請求。
public actor FakeTransport: HTTPTransport {
    public enum Reply: Sendable {
        case response(HTTPResponse)
        case failure(any Error)

        public static func json(_ text: String, status: Int = 200) -> Reply {
            .response(HTTPResponse(status: status, body: Data(text.utf8)))
        }
    }

    private var replies: [Reply]
    /// 排好的回應用完後一律回這個，nil 表示直接讓測試失敗
    private let fallback: Reply?
    public private(set) var requests: [HTTPRequest] = []

    public init(replies: [Reply], fallback: Reply? = nil) {
        self.replies = replies
        self.fallback = fallback
    }

    public init(json: String, status: Int = 200) {
        self.init(replies: [.json(json, status: status)], fallback: .json(json, status: status))
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        let reply = replies.isEmpty ? fallback : replies.removeFirst()
        guard let reply else {
            throw HTTPError.transport(message: "沒有準備回應給第 \(requests.count) 次請求")
        }
        switch reply {
        case .response(let response): return response
        case .failure(let error): throw error
        }
    }

    /// 第 index 次請求的 body 解成 JSON（JSONValue 是 Sendable，可以跨 actor 拿出來比對）
    public func requestBody(_ index: Int) throws -> JSONValue {
        let body = requests[index].body ?? Data()
        return try JSONDecoder().decode(JSONValue.self, from: body)
    }

    public var requestCount: Int { requests.count }
}
