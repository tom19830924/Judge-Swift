import Foundation
import Foundry
import GeminiKit

/// 把 Gemini SDK 接到 Judge 的 ModelClient 協定上。
///
/// 組歷史的規則跟 ``AnthropicModel`` 一樣（見 docs/schema.md）：同一個 provider、同一個模型
/// 產生的訊息用原文送回，`thoughtSignature` 才會留在原本那個 part 上；其他訊息用通用格式，
/// 別家的推理不送。
public struct GeminiModel: ModelClient {
    public var model: String { client.model }
    let client: GeminiClient
    /// 設定檔的 provider id
    public let provider: String
    /// nil 不送，交給模型預設
    let thinkingLevel: String?

    /// Google 文件給的假簽章：同一輪裡的工具呼叫沒有簽章會被拒絕，
    /// 別家產生的工具呼叫拿不到真的簽章，用它頂替（Goose、Pydantic AI 的做法）
    static let placeholderSignature = "skip_thought_signature_validator"

    public init(client: GeminiClient, provider: String, thinkingLevel: String? = nil) {
        self.client = client
        self.provider = provider
        self.thinkingLevel = thinkingLevel
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        // 推理摘要一律要：log 才看得到推理在想什麼。快取是服務商自動做的，不用標
        let wire = client.makeRequest(
            system: request.system,
            contents: contents(request.messages),
            tools: request.tools.map(Self.declaration),
            thinking: GeminiThinkingConfig(includeThoughts: true, thinkingLevel: thinkingLevel),
        )
        do {
            return response(from: try await client.send(wire))
        } catch GeminiError.contextTooLong(let detail) {
            throw ModelError.contextTooLong(detail: detail)
        }
    }

    static func declaration(_ spec: ToolSpec) -> GeminiFunctionDeclaration {
        GeminiFunctionDeclaration(
            name: spec.name, description: spec.description, parameters: spec.inputSchema)
    }

    /// 整段歷史翻成 contents。
    ///
    /// 工具結果要帶工具名稱（通用的工具結果只有 id），所以先走一遍記下每個呼叫的名稱；
    /// 呼叫送出去時有沒有帶 id 也要記：沒帶 id 的呼叫，結果也不能帶。
    func contents(_ messages: [Message]) -> [GeminiContent] {
        var calls: [String: (name: String, sentID: Bool)] = [:]
        // 「這一輪」從最後一則有文字的用戶訊息開始，簽章只有這一輪的工具呼叫需要
        let turnStart = messages.lastIndex { message in
            message.role == .user
                && message.content.contains { if case .text = $0 { return true } else { return false } }
        }
        var result: [GeminiContent] = []
        for (index, message) in messages.enumerated() {
            var parts: [JSONValue]
            if message.role == .user {
                parts = message.content.compactMap { Self.userPart($0, calls: calls) }
            } else {
                let pairs = modelParts(message)
                // 用通用區塊的 id 記：舊版模型不給 id 時是我們自己產的，原文裡沒有，
                // 工具結果拿的卻是這個 id
                for (block, part) in pairs {
                    guard case .toolCall(let call) = block else { continue }
                    calls[call.id] = (call.name, part["functionCall"]?["id"] != nil)
                }
                parts = pairs.map(\.part)
                if let turnStart, index > turnStart { parts = parts.map(Self.signed) }
            }
            guard !parts.isEmpty else { continue }
            result.append(GeminiContent(role: message.role == .user ? "user" : "model", parts: parts))
        }
        return result
    }

    /// 自己產的用原文，其他的用通用格式。連同對應的通用區塊一起回傳，呼叫端要用它記工具名稱
    func modelParts(_ message: Message) -> [(block: ContentBlock, part: JSONValue)] {
        let raw = message.rawBlocks(provider: provider, model: model)
        return message.content.enumerated().compactMap { index, block in
            guard let part = raw?[index] ?? Self.modelPart(block) else { return nil }
            return (block, part)
        }
    }

    /// 通用格式翻成 part。推理不送：簽章只有原本那個模型認得，摘要文字也不該當成對話內容
    static func modelPart(_ block: ContentBlock) -> JSONValue? {
        switch block {
        case .text(let text):
            return text.isEmpty ? nil : ["text": .string(text)]
        case .toolCall(let call):
            return [
                "functionCall": [
                    "name": .string(call.name), "args": .object(call.input), "id": .string(call.id),
                ]
            ]
        case .toolResult, .reasoning:
            return nil
        }
    }

    /// 工具結果的 response 要是物件，失敗和成功分開放，模型才分得出來
    static func userPart(_ block: ContentBlock, calls: [String: (name: String, sentID: Bool)]) -> JSONValue? {
        switch block {
        case .text(let text):
            return text.isEmpty ? nil : ["text": .string(text)]
        case .toolResult(let result):
            let call = calls[result.callID]
            var response: [String: JSONValue] = ["name": .string(call?.name ?? result.callID)]
            if call?.sentID ?? true { response["id"] = .string(result.callID) }
            response["response"] =
                result.isError ? ["error": .string(result.content)] : ["output": .string(result.content)]
            return ["functionResponse": .object(response)]
        case .toolCall, .reasoning:
            return nil
        }
    }

    /// 沒有簽章的工具呼叫補上假簽章，有的維持原樣
    static func signed(_ part: JSONValue) -> JSONValue {
        guard var object = part.objectValue, object["functionCall"] != nil, object["thoughtSignature"] == nil
        else {
            return part
        }
        object["thoughtSignature"] = .string(placeholderSignature)
        return .object(object)
    }

    func response(from response: GeminiResponse) -> ModelResponse {
        guard let candidate = response.candidates.first else {
            // 通常是請求被擋下（promptFeedback），沒有任何候選回答
            return ModelResponse(content: [], stopReason: .other, rawStopReason: "沒有候選回答")
        }
        var content: [ContentBlock] = []
        var raw: [JSONValue?] = []
        for (part, original) in zip(candidate.parts, candidate.rawParts) {
            guard let block = Self.contentBlock(from: part) else { continue }
            content.append(block)
            raw.append(original)
        }
        let calls = content.contains { if case .toolCall = $0 { return true } else { return false } }
        return ModelResponse(
            content: content,
            raw: raw,
            stopReason: Self.stopReason(candidate.finishReason, hasCalls: calls),
            rawStopReason: candidate.finishReason,
            usage: Self.usage(from: response.usageMetadata),
        )
    }

    /// 收推理、文字和工具呼叫。
    ///
    /// 空的文字如果掛著簽章也要收：簽章要原樣送回，而原文靠區塊的位置對回來，
    /// 略過這塊就連簽章一起丟了。別家的轉接器會跳過空文字，不會送出去。
    static func contentBlock(from part: GeminiPart) -> ContentBlock? {
        if let call = part.functionCall {
            // 舊版模型不給 id，自己產一個，工具結果才配得回來
            let id = call.id ?? "call_" + UUID().uuidString.lowercased()
            return .toolCall(ToolCall(id: id, name: call.name, input: call.args?.objectValue ?? [:]))
        }
        if part.thought == true {
            return .reasoning(Reasoning(text: part.text ?? ""))
        }
        if let text = part.text, !text.isEmpty || part.thoughtSignature != nil {
            return .text(text)
        }
        return nil
    }

    /// 呼叫工具時 finishReason 也是 STOP，要看有沒有工具呼叫
    static func stopReason(_ raw: String?, hasCalls: Bool) -> StopReason {
        if hasCalls { return .toolUse }
        switch raw {
        case "STOP": return .end
        case "MAX_TOKENS": return .maxTokens
        default: return .other
        }
    }

    /// 回答和推理分開算，加起來才是這次的輸出量
    static func usage(from usage: GeminiUsage?) -> Usage? {
        guard let usage, let input = usage.promptTokenCount else { return nil }
        return Usage(
            inputTokens: input,
            outputTokens: (usage.candidatesTokenCount ?? 0) + (usage.thoughtsTokenCount ?? 0),
            cacheReadTokens: usage.cachedContentTokenCount ?? 0)
    }
}

/// Gemini 原生格式（`/v1/models/{model}:generateContent`），設定檔的 `api` 填 `gemini`。
public enum GeminiAPI {
    public static let definition = ModelAPI(
        id: "gemini",
        displayName: "Gemini generateContent",
        options: [SettingField(key: "effort", label: "推理力度", required: false)],
        create: { try makeModel($0) },
    )

    /// effort 對應 Gemini 的 thinkingLevel。打錯時列出來
    static let efforts = ["minimal", "low", "medium", "high"]

    static func makeModel(_ endpoint: ModelEndpoint) throws -> GeminiModel {
        let options = try endpoint.options.decode(GeminiOptions.self, owner: endpoint.label)
        if let effort = options.effort, !efforts.contains(effort) {
            throw InvalidSetting(
                owner: endpoint.label, key: "effort",
                reason: "只能填 \(efforts.joined(separator: "、"))，現在是「\(effort)」")
        }
        return GeminiModel(
            client: GeminiClient(baseURL: endpoint.baseURL, apiKey: endpoint.apiKey, model: endpoint.model),
            provider: endpoint.provider, thinkingLevel: options.effort)
    }
}

/// Gemini 格式的模型在設定檔裡能帶的參數
struct GeminiOptions: Decodable {
    /// 對應 thinkingLevel；不寫就不送，交給模型預設
    var effort: String?
}
