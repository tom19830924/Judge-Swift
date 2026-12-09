import AnthropicKit
import Foundation
import Foundry
import HTTPKit
import JudgeKit
import OpenAIKit
import TestSupport
import Testing

@testable import JudgeKit

/// 實機錄下「換模型」前後真正送出和收到的 JSON，給 docs/api/model-switch-example.md 用。
///
/// 第 1 輪用 mixroute 的 Claude、第 2 輪換成 mixroute 的 GPT，各跑兩步（查天氣、回答）。
/// 走的是 Judge 實際的 Agent 和轉接器，只在 HTTP 那一層多錄一份，所以錄到的就是程式真正送出去的內容。
///
///     JUDGE_LIVE=1 swift test --filter LiveSwitchRecordTest
///
/// 錄到的內容存在 /tmp/model-switch-record.json（key 已經遮掉）。
@Suite("LiveSwitchRecordTest")
struct LiveSwitchRecordTest {
    static let output = "/tmp/model-switch-record.json"
    static let systemPrompt = "你是一個簡潔的助理。需要資訊時使用工具，一次只查一個城市。每次呼叫工具之前，先簡短想一下下一步要做什麼。"

    /// 回固定資料的天氣工具，讓兩輪的結果可以預期
    struct WeatherTool: Tool {
        var spec: ToolSpec {
            ToolSpec(
                name: "get_weather", description: "查詢城市目前的天氣",
                inputSchema: ToolSpec.objectSchema(["city": "城市名稱"]))
        }

        func run(input: [String: JSONValue], context: ToolContext) async throws -> String {
            switch input["city"]?.stringValue {
            case "台北": return #"{"city": "台北", "temp_c": 18, "condition": "小雨"}"#
            case "高雄": return #"{"city": "高雄", "temp_c": 27, "condition": "晴"}"#
            default: return #"{"error": "沒有這個城市"}"#
            }
        }
    }

    /// 照常送出請求，順便把請求和回覆記下來
    actor Recorder {
        private var entries: [[String: Any]] = []
        var count: Int { entries.count }

        func json() throws -> Data {
            try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .sortedKeys])
        }

        func add(_ request: HTTPRequest, _ response: HTTPResponse) {
            var headers = request.headers
            for key in headers.keys where ["x-api-key", "authorization"].contains(key.lowercased()) {
                headers[key] = "<key>"
            }
            entries.append([
                "method": request.method,
                "url": request.url.absoluteString,
                "headers": headers,
                "request": String(decoding: request.body ?? Data(), as: UTF8.self),
                "status": response.status,
                "response": String(decoding: response.body, as: UTF8.self),
            ])
        }
    }

    struct RecordingTransport: HTTPTransport {
        let inner = URLSessionTransport()
        let recorder: Recorder

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            let response = try await inner.send(request)
            await recorder.add(request, response)
            return response
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["JUDGE_LIVE"] == "1"))
    func record() async throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().path
        let agentName = ProcessInfo.processInfo.environment["JUDGE_LIVE_AGENT"] ?? "judge"
        let secrets = DotEnv.load(from: repo + "/.judge/" + agentName + "/.env")
        let key = try #require(secrets["MIXROUTE_API_KEY"])
        let base = "https://api.mixroute.ai"
        let recorder = Recorder()
        let transport = RecordingTransport(recorder: recorder)

        // 參數跟之前 judge-dev 的設定一樣
        let claude = AnthropicModel(
            client: AnthropicClient(baseURL: base, apiKey: key, model: "claude-opus-5", transport: transport),
            provider: "mixroute", thinking: true, effort: .high)
        let gpt = OpenAIModel(
            client: OpenAIClient(baseURL: base, apiKey: key, model: "gpt-6.1-sol", transport: transport),
            provider: "mixroute", effort: "high")
        let catalog = ModelCatalog(options: [
            ModelOption(client: claude, api: "anthropic"), ModelOption(client: gpt, api: "openai"),
        ])
        let agent = Agent(
            models: ModelSelection(catalog: catalog), channel: FakeChannel(),
            store: try await SessionStore(path: ":memory:"), tools: [WeatherTool()], logger: .standard
        ) { Self.systemPrompt }

        let chat = "switch-record"
        await agent.handleMessage(IncomingMessage(chatID: chat, userID: "1", text: "查台北現在的天氣。"))
        await agent.drain()
        await agent.handleMessage(
            IncomingMessage(
                chatID: chat, userID: "1", text: "/providers 2",
                command: CommandInvocation(name: "providers", argument: "2")))
        await agent.drain()
        await agent.handleMessage(
            IncomingMessage(chatID: chat, userID: "1", text: "再查高雄的天氣，跟台北比一比哪裡比較熱。"))
        await agent.drain()

        try await recorder.json().write(to: URL(fileURLWithPath: Self.output))
        print("錄了 \(await recorder.count) 次請求，存到 \(Self.output)")
    }
}
