import Foundation
import Foundry
import OpenAIKit

/// 把 OpenAI Responses SDK 接到 Judge 的 ModelClient 協定上。
///
/// 組歷史的規則跟 ``AnthropicModel`` 一樣（見 docs/schema.md）：同一個 provider、同一個模型
/// 產生的訊息用原文送回，加密推理才送得回去；其他訊息用通用格式，別家的推理不送。
public struct OpenAIModel: ModelClient {
    public var model: String { client.model }
    let client: OpenAIClient
    /// 設定檔的 provider id
    public let provider: String
    /// nil 不送，交給模型預設
    let effort: String?

    public init(client: OpenAIClient, provider: String, effort: String? = nil) {
        self.client = client
        self.provider = provider
        self.effort = effort
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        // 摘要一律要：log 才看得到推理在想什麼。快取是服務商自動做的，不用標
        let wire = client.makeRequest(
            instructions: request.system,
            input: input(request.messages),
            tools: request.tools.map(Self.tool),
            reasoning: OpenAIReasoning(effort: effort, summary: "auto"),
        )
        do {
            return response(from: try await client.send(wire))
        } catch OpenAIError.contextTooLong(let detail) {
            throw ModelError.contextTooLong(detail: detail)
        }
    }

    static func tool(_ spec: ToolSpec) -> OpenAITool {
        OpenAITool(name: spec.name, description: spec.description, parameters: spec.inputSchema)
    }

    /// 整段歷史翻成 input 項目。Responses 不是用「訊息」組織，而是一串項目，
    /// 所以一則訊息可能拆成好幾個項目（例如工具結果每個一項）。
    func input(_ messages: [Message]) -> [JSONValue] {
        messages.flatMap { $0.role == .user ? Self.userItems($0) : assistantItems($0) }
    }

    /// 工具結果每個一項，排在用戶的文字前面：它們要緊接著上一則的工具呼叫
    static func userItems(_ message: Message) -> [JSONValue] {
        var results: [JSONValue] = []
        var texts: [JSONValue] = []
        for block in message.content {
            switch block {
            case .toolResult(let result):
                results.append(
                    [
                        "type": "function_call_output", "call_id": .string(result.callID),
                        "output": .string(result.content),
                    ])
            case .text(let text) where !text.isEmpty:
                texts.append(["type": "input_text", "text": .string(text)])
            default:
                continue
            }
        }
        return results + (texts.isEmpty ? [] : [["role": "user", "content": .array(texts)]])
    }

    /// 自己產的用原文，其他的用通用格式
    func assistantItems(_ message: Message) -> [JSONValue] {
        guard let raw = message.rawBlocks(provider: provider, model: model) else {
            return message.content.compactMap(Self.item)
        }
        return zip(message.content, raw).compactMap { block, raw in
            raw.flatMap(Self.replay) ?? Self.item(block)
        }
    }

    /// 原文送回去，但拿掉項目自己的 id：不存對話（store: false）時，
    /// 服務商查不到這些 id，帶著可能被拒絕（Hermes、Pydantic AI 也會拿掉）。
    /// 推理少了加密內容就送不回去，改走通用格式（也就是不送）。
    static func replay(_ raw: JSONValue) -> JSONValue? {
        guard var item = raw.objectValue else { return nil }
        item.removeValue(forKey: "id")
        if item["type"] == "reasoning", item["encrypted_content"]?.stringValue == nil { return nil }
        return .object(item)
    }

    /// 通用格式翻成 input 項目。回 nil 表示不送。
    /// 推理不送：加密推理只有原本那個模型讀得懂，摘要文字也不該當成對話內容。
    static func item(_ block: ContentBlock) -> JSONValue? {
        switch block {
        case .text(let text):
            guard !text.isEmpty else { return nil }
            return ["role": "assistant", "content": [["type": "output_text", "text": .string(text)]]]
        case .toolCall(let call):
            return [
                "type": "function_call", "call_id": .string(call.id), "name": .string(call.name),
                // 參數要是 JSON 字串，不是物件
                "arguments": .string(Self.arguments(call.input)),
            ]
        case .toolResult, .reasoning:
            return nil
        }
    }

    static func arguments(_ input: [String: JSONValue]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(input)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    func response(from response: OpenAIResponse) -> ModelResponse {
        var content: [ContentBlock] = []
        var raw: [JSONValue?] = []
        for (item, original) in zip(response.output, response.rawOutput) {
            guard let block = Self.contentBlock(from: item) else { continue }
            content.append(block)
            raw.append(original)
        }
        let calls = content.contains { if case .toolCall = $0 { return true } else { return false } }
        return ModelResponse(
            content: content,
            raw: raw,
            stopReason: Self.stopReason(
                status: response.status, incomplete: response.incompleteReason, hasCalls: calls),
            rawStopReason: response.incompleteReason ?? response.status,
            usage: Self.usage(from: response.usage),
        )
    }

    /// 只收推理、文字和工具呼叫；不認得的項目略過，不要讓整則回應壞掉
    static func contentBlock(from item: OpenAIOutputItem) -> ContentBlock? {
        switch item.type {
        case "reasoning":
            // 加密內容在原文裡，送回去時從原文拿
            return .reasoning(Reasoning(text: item.text))
        case "message":
            let text = item.text
            return text.isEmpty ? nil : .text(text)
        case "function_call":
            guard let id = item.callID, let name = item.name else { return nil }
            return .toolCall(ToolCall(id: id, name: name, input: input(fromArguments: item.arguments)))
        default:
            return nil
        }
    }

    /// 參數是 JSON 字串。解不開就當成沒有參數：工具自己會回報缺了什麼，模型看得到
    static func input(fromArguments arguments: String?) -> [String: JSONValue] {
        guard let arguments, let data = arguments.data(using: .utf8),
            let value = try? JSONDecoder().decode([String: JSONValue].self, from: data)
        else { return [:] }
        return value
    }

    /// 沒有停止原因欄位：有工具呼叫就是要用工具；incomplete 看原因；completed 是講完了
    static func stopReason(status: String?, incomplete: String?, hasCalls: Bool) -> StopReason {
        if hasCalls { return .toolUse }
        switch status {
        case "completed": return .end
        case "incomplete": return incomplete == "max_output_tokens" ? .maxTokens : .other
        default: return .other
        }
    }

    /// input_tokens 已經含快取命中的部分，直接就是總量
    static func usage(from usage: OpenAIUsage?) -> Usage? {
        guard let usage, let input = usage.inputTokens else { return nil }
        return Usage(
            inputTokens: input, outputTokens: usage.outputTokens ?? 0,
            cacheReadTokens: usage.inputTokensDetails?.cachedTokens ?? 0)
    }
}

/// OpenAI Responses 格式（`/v1/responses`），設定檔的 `api` 填 `openai`。
public enum OpenAIAPI {
    public static let definition = ModelAPI(
        id: "openai",
        displayName: "OpenAI Responses",
        options: [SettingField(key: "effort", label: "推理力度", required: false)],
        create: { try makeModel($0) },
    )

    /// effort 能填的值。打錯時列出來
    static let efforts = ["none", "minimal", "low", "medium", "high", "xhigh"]

    static func makeModel(_ endpoint: ModelEndpoint) throws -> OpenAIModel {
        let options = try endpoint.options.decode(OpenAIOptions.self, owner: endpoint.label)
        if let effort = options.effort, !efforts.contains(effort) {
            throw InvalidSetting(
                owner: endpoint.label, key: "effort",
                reason: "只能填 \(efforts.joined(separator: "、"))，現在是「\(effort)」")
        }
        // ChatGPT 登入的 token 會換新，每次請求都向 session 要目前的
        let authorization: OpenAIAuthorization
        switch endpoint.auth {
        case .apiKey(let key):
            authorization = .apiKey(key)
        case .chatGPT(let session):
            authorization = .chatGPT { forceRefresh in try await session.tokens(forceRefresh: forceRefresh) }
        }
        return OpenAIModel(
            client: OpenAIClient(
                baseURL: endpoint.baseURL, authorization: authorization, model: endpoint.model),
            provider: endpoint.provider, effort: options.effort)
    }
}

/// OpenAI 格式的模型在設定檔裡能帶的參數
struct OpenAIOptions: Decodable {
    /// 不寫就不送，交給模型預設
    var effort: String?
}
