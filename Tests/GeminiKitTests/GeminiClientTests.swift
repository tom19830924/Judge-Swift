import Foundation
import Foundry
import HTTPKit
import TestSupport
import Testing

@testable import GeminiKit

@Suite("GeminiClient")
struct GeminiClientTests {
    func makeClient(_ transport: FakeTransport, model: String = "gemini-test") -> GeminiClient {
        GeminiClient(
            baseURL: "https://api.example.com/", apiKey: "K", model: model, transport: transport, retry: .none
        )
    }

    /// 2026-12-08 經過 mixroute 實際收到的回覆（截短）：推理摘要，加上掛著簽章的工具呼叫
    let toolCallBody = """
        {"candidates":[{"content":{"role":"model","parts":[
          {"text":"Okay, here's my thought process","thought":true},
          {"functionCall":{"name":"get_weather","args":{"city":"台北"},"id":"call_1"},"thoughtSignature":"SIG1"}]},
          "finishReason":"STOP","index":0,"finishMessage":"Model generated function call(s)."}],
        "usageMetadata":{"promptTokenCount":135,"candidatesTokenCount":22,"totalTokenCount":255,
                         "thoughtsTokenCount":98,"serviceTier":"standard"},
        "modelVersion":"gemini-test","responseId":"r1"}
        """

    func request(_ client: GeminiClient) -> GeminiRequest {
        client.makeRequest(system: "S", contents: [GeminiContent(role: "user", parts: [["text": "嗨"]])])
    }

    @Test("解出推理摘要、工具呼叫、簽章和用量，part 的原文一一對應")
    func parsesParts() async throws {
        let client = makeClient(FakeTransport(json: toolCallBody))
        let response = try await client.send(request(client))
        let candidate = try #require(response.candidates.first)
        #expect(candidate.finishReason == "STOP")
        #expect(candidate.parts[0].thought == true)
        #expect(candidate.parts[1].functionCall?.name == "get_weather")
        #expect(candidate.parts[1].functionCall?.args == ["city": "台北"])
        #expect(candidate.parts[1].functionCall?.id == "call_1")
        #expect(candidate.parts[1].thoughtSignature == "SIG1")
        #expect(candidate.rawParts.count == 2)
        #expect(candidate.rawParts[1]["thoughtSignature"] == "SIG1")
        #expect(response.usageMetadata?.thoughtsTokenCount == 98)
        #expect(response.usageMetadata?.candidatesTokenCount == 22)
    }

    @Test("模型名稱放在網址上，key 放 x-goog-api-key，路徑用 /v1")
    func buildsRequest() async throws {
        let transport = FakeTransport(json: toolCallBody)
        let client = makeClient(transport)
        _ = try await client.send(request(client))
        let httpRequest = await transport.requests[0]
        #expect(
            httpRequest.url.absoluteString == "https://api.example.com/v1/models/gemini-test:generateContent")
        #expect(httpRequest.headers["x-goog-api-key"] == "K")
        #expect(httpRequest.method == "POST")
    }

    @Test("system 放 systemInstruction，工具外面包 functionDeclarations，輸出上限放 generationConfig")
    func encodesRequest() async throws {
        let transport = FakeTransport(json: toolCallBody)
        let client = makeClient(transport)
        _ = try await client.send(
            client.makeRequest(
                system: "S", contents: [GeminiContent(role: "user", parts: [["text": "嗨"]])],
                tools: [
                    GeminiFunctionDeclaration(
                        name: "read_file", description: "讀檔", parameters: ["type": "object"])
                ],
                thinking: GeminiThinkingConfig(includeThoughts: true, thinkingLevel: "high")))
        let body = try await transport.requestBody(0)
        #expect(body["systemInstruction"] == ["parts": [["text": "S"]]])
        #expect(body["contents"] == [["role": "user", "parts": [["text": "嗨"]]]])
        let declaration = body["tools"]?.arrayValue?.first?["functionDeclarations"]?.arrayValue?.first
        #expect(declaration?["name"] == "read_file")
        #expect(body["generationConfig"]?["maxOutputTokens"] == 16_000)
        #expect(
            body["generationConfig"]?["thinkingConfig"] == ["includeThoughts": true, "thinkingLevel": "high"])
    }

    @Test("沒工具時不送 tools")
    func omitsEmptyTools() async throws {
        let transport = FakeTransport(json: toolCallBody)
        let client = makeClient(transport)
        _ = try await client.send(request(client))
        #expect(try await transport.requestBody(0)["tools"] == nil)
    }

    @Test("上下文超長的 400 翻成專門的錯誤")
    func detectsContextTooLong() async throws {
        let transport = FakeTransport(
            json:
                #"{"error":{"message":"The input token count exceeds the maximum number of tokens allowed"}}"#,
            status: 400)
        let client = makeClient(transport)
        await #expect(throws: GeminiError.self) { _ = try await client.send(request(client)) }
    }
}
