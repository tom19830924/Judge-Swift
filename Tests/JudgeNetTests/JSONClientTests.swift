import Foundation
import JudgeTestSupport
import Testing

@testable import JudgeNet

@Suite("JSONClient")
struct JSONClientTests {
    struct Payload: Codable, Equatable {
        var name: String
        var count: Int
    }

    func request(_ path: String = "https://example.com/x") -> HTTPRequest {
        HTTPRequest(url: URL(string: path)!)
    }

    @Test("成功時解出 JSON")
    func decodesJSON() async throws {
        let transport = FakeTransport(json: #"{"name":"a","count":2}"#)
        let client = JSONClient(transport: transport, retry: .none)
        let payload: Payload = try await client.send(request())
        #expect(payload == Payload(name: "a", count: 2))
    }

    @Test("4xx 不重試，直接丟 status 錯誤")
    func failsOnClientError() async throws {
        let transport = FakeTransport(replies: [.json(#"{"error":"bad"}"#, status: 400)])
        let client = JSONClient(transport: transport, retry: RetryPolicy(maxAttempts: 3, baseDelay: .zero))
        await #expect(throws: HTTPError.self) {
            let _: Payload = try await client.send(request())
        }
        #expect(await transport.requestCount == 1)
    }

    @Test("5xx 會重試到成功")
    func retriesServerError() async throws {
        let transport = FakeTransport(replies: [
            .json("boom", status: 500),
            .json(#"{"name":"b","count":1}"#),
        ])
        let client = JSONClient(transport: transport, retry: RetryPolicy(maxAttempts: 3, baseDelay: .zero))
        let payload: Payload = try await client.send(request())
        #expect(payload.name == "b")
        #expect(await transport.requestCount == 2)
    }

    @Test("重試次數用完就報錯")
    func givesUpAfterMaxAttempts() async throws {
        let transport = FakeTransport(replies: [], fallback: .json("boom", status: 503))
        let client = JSONClient(transport: transport, retry: RetryPolicy(maxAttempts: 2, baseDelay: .zero))
        await #expect(throws: HTTPError.self) {
            let _: Payload = try await client.send(request())
        }
        #expect(await transport.requestCount == 2)
    }

    @Test("解不出來時報 decoding 錯誤")
    func reportsDecodingError() async throws {
        let transport = FakeTransport(json: #"{"unexpected":true}"#)
        let client = JSONClient(transport: transport, retry: .none)
        do {
            let _: Payload = try await client.send(request())
            Issue.record("應該要丟錯")
        } catch HTTPError.decoding {
            // 預期
        }
    }

    @Test("連線層失敗也會重試")
    func retriesTransportFailure() async throws {
        let transport = FakeTransport(replies: [
            .failure(HTTPError.transport(message: "斷線")),
            .json(#"{"name":"c","count":0}"#),
        ])
        let client = JSONClient(transport: transport, retry: RetryPolicy(maxAttempts: 3, baseDelay: .zero))
        let payload: Payload = try await client.send(request())
        #expect(payload.name == "c")
    }

    @Test("取消不會被當成可重試的錯誤")
    func propagatesCancellation() async throws {
        let transport = FakeTransport(replies: [], fallback: .failure(CancellationError()))
        let client = JSONClient(transport: transport, retry: RetryPolicy(maxAttempts: 3, baseDelay: .zero))
        await #expect(throws: CancellationError.self) {
            let _: Payload = try await client.send(request())
        }
        #expect(await transport.requestCount == 1)
    }

    @Test("哪些狀態碼該重試")
    func retryablePolicy() {
        let policy = RetryPolicy.default
        #expect(policy.isRetryable(status: 429))
        #expect(policy.isRetryable(status: 500))
        #expect(policy.isRetryable(status: 408))
        #expect(!policy.isRetryable(status: 400))
        #expect(!policy.isRetryable(status: 404))
    }

    @Test("HTTPResponse 的輔助方法")
    func responseHelpers() {
        let response = HTTPResponse(status: 204, body: Data("abcdef".utf8))
        #expect(response.isSuccess)
        #expect(response.text(max: 3) == "abc")
        #expect(!HTTPResponse(status: 500, body: Data()).isSuccess)
    }
}
