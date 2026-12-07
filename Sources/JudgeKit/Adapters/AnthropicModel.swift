import AnthropicKit
import Foundation
import Foundry

/// 把 Anthropic SDK 接到 Judge 的 ModelClient 協定上。
/// 兩邊互不認識：SDK 只管 API 格式，Judge 只管代理人的概念，翻譯的工作在這裡。
public struct AnthropicModel: ModelClient {
    public var model: String { client.model }
    let client: AnthropicClient
    /// config 的 provider id（anthropic、mixroute）。專屬資料（簽章）標這個，
    /// 讀回來時也比對這個：簽章綁帳號，同樣是 /messages 格式、換了閘道就不認。
    let provider: String
    /// 是否標記 prompt caching 斷點
    let promptCache: Bool
    /// true 開推理、false 關推理、nil 不送（交給模型預設）
    let thinking: Bool?
    /// nil 不送，交給模型預設
    let effort: AnthropicEffort?

    public init(
        client: AnthropicClient, provider: String, promptCache: Bool = true, thinking: Bool? = nil,
        effort: AnthropicEffort? = nil,
    ) {
        self.client = client
        self.provider = provider
        self.promptCache = promptCache
        self.thinking = thinking
        self.effort = effort
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        // 設定關掉、或這次請求本身不值得快取，兩者任一成立就不標斷點
        let cache = promptCache && request.cachePrompt
        let wire = client.makeRequest(
            system: Self.systemBlocks(request.system, promptCache: cache),
            messages: messages(request.messages, promptCache: cache),
            tools: request.tools.map(Self.tool),
            // 開的時候要摘要：log 才看得到推理在想什麼。顯示方式不影響計費
            thinking: thinking.map { $0 ? .adaptive(display: "summarized") : .disabled },
            outputConfig: effort.map { AnthropicOutputConfig(effort: $0) },
        )
        do {
            return response(from: try await client.send(wire))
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
    /// 推理塊不管推理開不開都原樣送回：關掉推理時帶著舊推理，API 一樣接受（實測過），
    /// 而模型讀得到自己之前怎麼想的。
    func messages(_ messages: [Message], promptCache: Bool) -> [AnthropicMessage] {
        let userIndexes = messages.indices.filter { messages[$0].role == .user }
        let marked = Set(promptCache ? userIndexes.suffix(2) : [])
        return messages.enumerated().compactMap { index, message in
            var content = message.content.compactMap(block)
            // 推理塊送不出去時可能整則變空（例如別家產的、只有推理的訊息）。
            // 空 content 會被 API 拒絕，整則不送；前後同角色的訊息 API 會自己合併
            guard !content.isEmpty else { return nil }
            // 標在最後一塊：斷點的意思是「到這裡為止」，標前面的話後面的塊就不在快取裡
            if marked.contains(index) {
                content[content.count - 1].cacheControl = .ephemeral
            }
            return AnthropicMessage(role: message.role == .user ? .user : .assistant, content: content)
        }
    }

    /// 翻成線路格式。回 nil 表示這塊不送出去。
    func block(_ block: ContentBlock) -> AnthropicContentBlock? {
        switch block {
        case .text(let text):
            return .text(text)
        case .toolCall(let call):
            return .toolUse(id: call.id, name: call.name, input: .object(call.input))
        case .toolResult(let result):
            return .toolResult(toolUseID: result.callID, content: result.content, isError: result.isError)
        case .reasoning(let reasoning):
            // 推理只有在同一個閘道、同一個模型產的才送：簽章綁帳號也綁模型。
            // 送不了就只剩通用部分，而推理的通用部分（摘要文字）不該當成對話內容送出去
            guard let extra = reasoning.extra, extra.usable(provider: provider, model: model),
                let signature = extra.data[Self.signatureKey]?.stringValue
            else { return nil }
            return .thinking(reasoning.text, signature: signature)
        }
    }

    func response(from response: AnthropicResponse) -> ModelResponse {
        ModelResponse(
            content: response.content.compactMap(contentBlock),
            stopReason: Self.stopReason(from: response.stopReason),
            rawStopReason: response.stopReason,
            usage: Self.usage(from: response.usage),
        )
    }

    /// 回應只會有 text、tool_use 和 thinking；欄位不齊或不認得的型別直接略過，不要讓整則回應壞掉
    func contentBlock(from wire: AnthropicContentBlock) -> ContentBlock? {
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
            // 標的是設定裡的模型名稱，不是回應的 model 欄位：讀回來時比對的也是設定
            return .reasoning(
                Reasoning(
                    text: wire.thinking ?? "",
                    extra: BlockExtra(
                        provider: provider, model: model, data: [Self.signatureKey: .string(signature)])))
        default:
            return nil
        }
    }

    /// 簽章在 ``BlockExtra/data`` 裡的 key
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
        ] + optionalFields,
        create: {
            try makeModel($0, provider: "anthropic", apiKeyName: "ANTHROPIC_API_KEY", owner: "Anthropic")
        },
    )

    public static let mixroute = ProviderDefinition(
        id: "mixroute",
        displayName: "mixroute（Anthropic Messages 相容閘道）",
        fields: [
            SettingField(key: "MIXROUTE_API_KEY", label: "mixroute API key", secret: true),
            SettingField(key: "baseURL", label: "API 網址", defaultValue: "https://api.mixroute.ai"),
            SettingField(key: "model", label: "模型", defaultValue: "claude-opus-5"),
        ] + optionalFields,
        create: { try makeModel($0, provider: "mixroute", apiKeyName: "MIXROUTE_API_KEY", owner: "mixroute") },
    )

    public static let all: [ProviderDefinition] = [anthropic, mixroute]

    /// 兩家共用的選填設定，對應 ``AnthropicSettings`` 的選填欄位
    static let optionalFields = [
        SettingField(key: "thinking", label: "推理開關", required: false),
        SettingField(key: "effort", label: "推理力度", required: false),
        SettingField(key: "promptCache", label: "prompt caching", required: false),
    ]

    static func makeModel(
        _ settings: Settings, provider: String, apiKeyName: String, owner: String
    ) throws -> AnthropicModel {
        let options = try settings.decode(AnthropicSettings.self, owner: owner)
        let client = AnthropicClient(
            baseURL: options.baseURL,
            apiKey: try settings.require(apiKeyName),
            model: options.model,
        )
        return AnthropicModel(
            client: client,
            provider: provider,
            promptCache: options.promptCache ?? true,
            thinking: options.thinking,
            effort: try options.effort.map { try effort($0, owner: owner) },
        )
    }

    /// effort 先解成字串再對照，打錯時才能列出可以填什麼
    static func effort(_ raw: String, owner: String) throws -> AnthropicEffort {
        guard let effort = AnthropicEffort(rawValue: raw) else {
            let allowed = AnthropicEffort.allCases.map(\.rawValue).joined(separator: "、")
            throw InvalidSetting(owner: owner, key: "effort", reason: "只能填 \(allowed)，現在是「\(raw)」")
        }
        return effort
    }
}

/// Anthropic 相容服務商在 config.json 的 settings。API key 不在這裡，從 .env 拿。
struct AnthropicSettings: Decodable {
    var baseURL: String
    var model: String
    /// true 開推理、false 關推理；不寫就不送，交給模型預設（Opus 5 之後預設是開的）
    var thinking: Bool?
    /// low / medium / high / xhigh / max；不寫就不送，交給模型預設
    var effort: String?
    /// 不寫是開。閘道的快取出問題時可以設 false 關掉斷點標記
    var promptCache: Bool?
}
