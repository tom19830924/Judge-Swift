import AnthropicKit
import Foundation
import Foundry

/// 把 Anthropic SDK 接到 Judge 的 ModelClient 協定上。
/// 兩邊互不認識：SDK 只管 API 格式，Judge 只管代理人的概念，翻譯的工作在這裡。
public struct AnthropicModel: ModelClient {
    public var model: String { client.model }
    let client: AnthropicClient
    /// 是否標記 prompt caching 斷點
    let promptCache: Bool
    /// 延伸思考的 token 預算，nil 表示關閉
    let thinkingBudget: Int?

    /// 推理塊上標的來源。換服務商之後，歷史裡對不上的推理就整塊濾掉。
    static let providerTag = "anthropic"

    public init(client: AnthropicClient, promptCache: Bool = true, thinkingBudget: Int? = nil) {
        self.client = client
        self.promptCache = promptCache
        self.thinkingBudget = thinkingBudget
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        // 設定關掉、或這次請求本身不值得快取，兩者任一成立就不標斷點
        let cache = promptCache && request.cachePrompt
        let wire = client.makeRequest(
            system: Self.systemBlocks(request.system, promptCache: cache),
            messages: Self.messages(
                request.messages, promptCache: cache, keepReasoning: thinkingBudget != nil),
            tools: request.tools.map(Self.tool),
            thinking: thinkingBudget.map(AnthropicThinking.init(budgetTokens:)),
        )
        do {
            return Self.response(from: try await client.send(wire))
        } catch AnthropicError.contextTooLong(let detail) {
            // 翻成跟服務商無關的錯誤，上層才不用認識 Anthropic
            throw ModelError.contextTooLong(detail: detail)
        }
    }

    static func systemBlocks(_ system: String, promptCache: Bool) -> [AnthropicContentBlock] {
        [.text(system, cacheControl: promptCache ? .ephemeral : nil)]
    }

    static func tool(_ spec: ToolSpec) -> AnthropicTool {
        AnthropicTool(name: spec.name, description: spec.description, inputSchema: spec.inputSchema)
    }

    /// 快取斷點標在最後兩則用戶訊息的最後一塊：最後一則讓下一次請求讀得到整段對話，
    /// 倒數第二則是上一次請求的結尾，確保這次一定命中上次寫入的快取
    /// （Anthropic 只往回找 20 個 block，一次很多來回時可能找不到）。
    ///
    /// `keepReasoning` 為 false 時會濾掉所有推理塊：延伸思考關掉時，
    /// 歷史裡殘留的推理帶著送出去會被 API 拒絕。
    static func messages(
        _ messages: [Message], promptCache: Bool, keepReasoning: Bool
    ) -> [AnthropicMessage] {
        let userIndexes = messages.indices.filter { messages[$0].role == .user }
        let marked = Set(promptCache ? userIndexes.suffix(2) : [])
        return messages.enumerated().map { index, message in
            var content = message.content.compactMap { block($0, keepReasoning: keepReasoning) }
            // 標在最後一塊：斷點的意思是「到這裡為止」，標前面的話後面的塊就不在快取裡
            if marked.contains(index), !content.isEmpty {
                content[content.count - 1].cacheControl = .ephemeral
            }
            return AnthropicMessage(role: message.role == .user ? .user : .assistant, content: content)
        }
    }

    /// 翻成線路格式。回 nil 表示這塊不送出去。
    static func block(_ block: ContentBlock, keepReasoning: Bool) -> AnthropicContentBlock? {
        switch block {
        case .text(let text):
            return .text(text)
        case .toolCall(let call):
            return .toolUse(id: call.id, name: call.name, input: .object(call.input))
        case .toolResult(let result):
            return .toolResult(toolUseID: result.callID, content: result.content, isError: result.isError)
        case .reasoning(let reasoning):
            // 別家產的推理帶不回來（簽章只有原廠認得），關掉延伸思考時連自己的也不能帶
            guard keepReasoning, reasoning.provider == providerTag,
                let signature = reasoning.state[signatureKey]?.stringValue
            else { return nil }
            return .thinking(reasoning.text, signature: signature)
        }
    }

    static func response(from response: AnthropicResponse) -> ModelResponse {
        ModelResponse(
            content: response.content.compactMap(contentBlock),
            stopReason: stopReason(from: response.stopReason),
            rawStopReason: response.stopReason,
            usage: usage(from: response.usage),
        )
    }

    /// 回應只會有 text、tool_use 和 thinking；欄位不齊或不認得的型別直接略過，不要讓整則回應壞掉
    static func contentBlock(from wire: AnthropicContentBlock) -> ContentBlock? {
        switch wire.type {
        case "text":
            guard let text = wire.text, !text.isEmpty else { return nil }
            return .text(text)
        case "tool_use":
            guard let id = wire.id, let name = wire.name else { return nil }
            return .toolCall(ToolCall(id: id, name: name, input: wire.input?.objectValue ?? [:]))
        case "thinking":
            // 沒有簽章就送不回去，留著只是佔位子
            guard let signature = wire.signature else { return nil }
            return .reasoning(
                Reasoning(
                    provider: providerTag, text: wire.thinking ?? "",
                    state: [signatureKey: .string(signature)]))
        default:
            return nil
        }
    }

    /// 簽章在 ``Reasoning/state`` 裡的 key
    static let signatureKey = "signature"

    static func stopReason(from raw: String?) -> StopReason {
        switch raw {
        case "end_turn", "stop_sequence": return .end
        case "tool_use": return .toolUse
        case "max_tokens": return .maxTokens
        default: return .other
        }
    }

    /// API 的 input_tokens 只算沒命中快取的部分，三個加起來才是這次送進去的總量
    static func usage(from usage: AnthropicUsage?) -> Usage? {
        guard let usage, let input = usage.inputTokens else { return nil }
        let write = usage.cacheCreationInputTokens ?? 0
        let read = usage.cacheReadInputTokens ?? 0
        return Usage(
            inputTokens: input + write + read,
            outputTokens: usage.outputTokens ?? 0,
            cacheWriteTokens: write,
            cacheReadTokens: read,
        )
    }
}

/// 用 Anthropic Messages API 的服務商定義。
/// 新增同格式的閘道只要在這裡多一項，不用改組裝的程式。
public enum AnthropicProviders {
    public static let anthropic = ProviderDefinition(
        id: "anthropic",
        displayName: "Anthropic",
        fields: [
            SettingField(
                key: "ANTHROPIC_API_KEY", label: "Anthropic API key", secret: true,
                hint: "在 console.anthropic.com 取得"),
            SettingField(key: "baseURL", label: "API 網址", defaultValue: "https://api.anthropic.com"),
            SettingField(key: "model", label: "模型", defaultValue: "claude-sonnet-4-5"),
        ],
        create: { try makeModel($0, apiKeyName: "ANTHROPIC_API_KEY") },
    )

    public static let mixroute = ProviderDefinition(
        id: "mixroute",
        displayName: "mixroute（Anthropic Messages 相容閘道）",
        fields: [
            SettingField(key: "MIXROUTE_API_KEY", label: "mixroute API key", secret: true),
            SettingField(key: "baseURL", label: "API 網址", defaultValue: "https://api.mixroute.ai"),
            SettingField(key: "model", label: "模型", defaultValue: "claude-opus-5"),
        ],
        create: { try makeModel($0, apiKeyName: "MIXROUTE_API_KEY") },
    )

    public static let all: [ProviderDefinition] = [anthropic, mixroute]

    static func makeModel(_ settings: Settings, apiKeyName: String) throws -> AnthropicModel {
        let client = AnthropicClient(
            baseURL: try settings.require("baseURL"),
            apiKey: try settings.require(apiKeyName),
            model: try settings.require("model"),
        )
        // promptCache 預設開，設 "off" 可以關掉（例如閘道的快取出問題時）
        return AnthropicModel(
            client: client, promptCache: settings["promptCache"] != "off",
            thinkingBudget: try thinkingBudget(settings["thinking"], maxTokens: client.maxTokens),
        )
    }

    /// 解析 `thinking` 設定：沒寫或寫 "off" 就是關閉，其餘要是合法的 token 預算。
    ///
    /// 值不合理時直接報錯，不要默默關掉讓用戶以為開了。上下限是 API 的硬規定：
    /// 至少 1024，而且要小於 max_tokens（推理也算輸出，兩者共用同一個額度）。
    static func thinkingBudget(_ raw: String?, maxTokens: Int) throws -> Int? {
        guard let raw, !raw.isEmpty, raw != "off" else { return nil }
        guard let budget = Int(raw) else {
            throw RuntimeError.message("設定 thinking 要是 token 預算的數字或 off，現在是「\(raw)」")
        }
        guard budget >= minimumThinkingBudget else {
            throw RuntimeError.message("設定 thinking 至少要 \(minimumThinkingBudget)，現在是 \(budget)")
        }
        guard budget < maxTokens else {
            throw RuntimeError.message("設定 thinking 要小於 maxTokens（\(maxTokens)），現在是 \(budget)")
        }
        return budget
    }

    /// API 規定的推理預算下限
    static let minimumThinkingBudget = 1024
}
