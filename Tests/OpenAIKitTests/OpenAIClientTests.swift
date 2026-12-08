import Foundation
import Foundry
import HTTPKit
import TestSupport
import Testing

@testable import OpenAIKit

@Suite("OpenAIClient")
struct OpenAIClientTests {
    func makeClient(_ transport: FakeTransport) -> OpenAIClient {
        OpenAIClient(
            baseURL: "https://api.example.com/", apiKey: "K", model: "gpt-test", transport: transport,
            retry: .none)
    }

    /// 2026-12-08 經過 mixroute 實際收到的回覆（截短）：推理、文字各一個項目
    let reasoningBody = """
        {"id":"resp_1","object":"response","status":"completed","model":"gpt-test",
        "content_filters":[],
        "output":[
          {"id":"rs_1","type":"reasoning","content":[],"encrypted_content":"gAAAA",
           "summary":[{"type":"summary_text","text":"**算一下**"}]},
          {"id":"msg_1","type":"message","status":"completed","phase":"final_answer","role":"assistant",
           "content":[{"type":"output_text","annotations":[],"logprobs":[],"text":"餘數是 23。"}]}],
        "usage":{"input_tokens":137,"input_tokens_details":{"cached_tokens":100},
                 "output_tokens":80,"output_tokens_details":{"reasoning_tokens":61}}}
        """

    let toolCallBody = """
        {"status":"completed","output":[
          {"id":"fc_1","type":"function_call","status":"completed","arguments":"{\\"city\\":\\"台北\\"}",
           "call_id":"call_1","name":"get_weather"}]}
        """

    @Test("解出推理、文字和用量，項目的原文一一對應")
    func parsesReasoningAndText() async throws {
        let response = try await makeClient(FakeTransport(json: reasoningBody)).send(
            OpenAIRequest(model: "gpt-test", instructions: "S", input: [], maxOutputTokens: 100))
        #expect(response.status == "completed")
        #expect(response.output.map(\.type) == ["reasoning", "message"])
        #expect(response.output[0].text == "**算一下**")
        #expect(response.output[0].encryptedContent == "gAAAA")
        #expect(response.output[1].text == "餘數是 23。")
        #expect(response.rawOutput.count == 2)
        // 原文連型別不認得的欄位都留著
        #expect(response.rawOutput[1]["phase"] == "final_answer")
        #expect(response.usage?.inputTokens == 137)
        #expect(response.usage?.inputTokensDetails?.cachedTokens == 100)
        #expect(response.usage?.outputTokensDetails?.reasoningTokens == 61)
    }

    @Test("工具呼叫的參數是 JSON 字串，call_id 和項目 id 分開")
    func parsesFunctionCall() async throws {
        let response = try await makeClient(FakeTransport(json: toolCallBody)).send(
            OpenAIRequest(model: "gpt-test", instructions: nil, input: [], maxOutputTokens: 100))
        let call = try #require(response.output.first)
        #expect(call.type == "function_call")
        #expect(call.id == "fc_1")
        #expect(call.callID == "call_1")
        #expect(call.name == "get_weather")
        #expect(call.arguments == #"{"city":"台北"}"#)
    }

    @Test("被截斷時看得出原因")
    func parsesIncomplete() async throws {
        let body = #"{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[]}"#
        let response = try await makeClient(FakeTransport(json: body)).send(
            OpenAIRequest(model: "gpt-test", instructions: nil, input: [], maxOutputTokens: 100))
        #expect(response.incompleteReason == "max_output_tokens")
    }

    @Test("網址去掉結尾斜線，key 用 Bearer")
    func buildsRequest() async throws {
        let transport = FakeTransport(json: toolCallBody)
        _ = try await makeClient(transport).send(
            OpenAIRequest(model: "gpt-test", instructions: nil, input: [], maxOutputTokens: 100))
        let request = await transport.requests[0]
        #expect(request.url.absoluteString == "https://api.example.com/v1/responses")
        #expect(request.headers["authorization"] == "Bearer K")
        #expect(request.method == "POST")
    }

    @Test("組出來的請求不讓服務商存對話，並要求回加密推理；沒工具時不送 tools")
    func makesStatelessRequest() async throws {
        let transport = FakeTransport(json: toolCallBody)
        let client = makeClient(transport)
        _ = try await client.send(
            client.makeRequest(
                instructions: "S", input: [["role": "user", "content": "嗨"]],
                reasoning: OpenAIReasoning(effort: "high", summary: "auto")))
        let body = try await transport.requestBody(0)
        #expect(body["model"] == "gpt-test")
        #expect(body["instructions"] == "S")
        #expect(body["store"] == false)
        #expect(body["include"] == ["reasoning.encrypted_content"])
        #expect(body["reasoning"] == ["effort": "high", "summary": "auto"])
        #expect(body["max_output_tokens"] == 16_000)
        #expect(body["tools"] == nil)
    }

    @Test("工具定義的格式")
    func encodesTools() async throws {
        let transport = FakeTransport(json: toolCallBody)
        let client = makeClient(transport)
        _ = try await client.send(
            client.makeRequest(
                instructions: "S", input: [],
                tools: [OpenAITool(name: "read_file", description: "讀檔", parameters: ["type": "object"])]))
        let tool = try await transport.requestBody(0)["tools"]?.arrayValue?.first
        #expect(
            tool == [
                "type": "function", "name": "read_file", "description": "讀檔",
                "parameters": ["type": "object"],
            ])
    }

    @Test("上下文超長的 400 翻成專門的錯誤，其他 400 照原樣")
    func detectsContextTooLong() async throws {
        let tooLong = FakeTransport(json: #"{"error":{"code":"context_length_exceeded"}}"#, status: 400)
        await #expect(throws: OpenAIError.self) {
            _ = try await makeClient(tooLong).send(
                OpenAIRequest(model: "gpt-test", instructions: nil, input: [], maxOutputTokens: 1))
        }
        let other = FakeTransport(json: #"{"error":{"code":"invalid_value"}}"#, status: 400)
        await #expect(throws: HTTPError.self) {
            _ = try await makeClient(other).send(
                OpenAIRequest(model: "gpt-test", instructions: nil, input: [], maxOutputTokens: 1))
        }
    }
}
