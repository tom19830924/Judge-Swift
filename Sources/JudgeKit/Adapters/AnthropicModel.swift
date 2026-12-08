import AnthropicKit
import Foundation
import Foundry

/// 把 Anthropic SDK 接到 Judge 的 ModelClient 協定上。
/// 兩邊互不認識：SDK 只管 API 格式，Judge 只管代理人的概念，翻譯的工作在這裡。
///
/// 組歷史的規則（見 docs/schema.md）：同一個 provider、同一個模型產生的訊息用原文送回，
/// 推理和簽章才完整；其他訊息用通用格式，別家的推理不送。
public struct AnthropicModel: ModelClient {
    public var model: String { client.model }
    let client: AnthropicClient
    /// 設定檔的 provider id。簽章綁帳號：同樣是 /messages 格式，換了閘道就不認
    public let provider: String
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
    func messages(_ messages: [Message], promptCache: Bool) -> [AnthropicMessage] {
        let userIndexes = messages.indices.filter { messages[$0].role == .user }
        let marked = Set(promptCache ? userIndexes.suffix(2) : [])
        return messages.enumerated().compactMap { index, message in
            var content = blocks(of: message)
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

    /// 一則訊息翻成線路格式：自己產的用原文，其他的用通用格式
    func blocks(of message: Message) -> [AnthropicContentBlock] {
        guard let raw = message.rawBlocks(provider: provider, model: model) else {
            return message.content.compactMap(Self.block)
        }
        return zip(message.content, raw).compactMap { block, raw in
            raw.flatMap(Self.replay) ?? Self.block(block)
        }
    }

    /// 原文送回去。只拿 API 要的欄位（解成型別時不認得的欄位會掉），
    /// 推理少了簽章、被遮掉的推理少了 data 都送不回去，改走通用格式
    static func replay(_ raw: JSONValue) -> AnthropicContentBlock? {
        guard var block = try? raw.decode(as: AnthropicContentBlock.self) else { return nil }
        block.cacheControl = nil
        switch block.type {
        case "thinking": return block.signature == nil ? nil : block
        case "redacted_thinking": return block.data == nil ? nil : block
        case "text": return block.text?.isEmpty == false ? block : nil
        default: return block
        }
    }

    /// 通用格式翻成線路格式。回 nil 表示這塊不送出去。
    ///
    /// 推理不送：簽章只有原廠認得，而推理的摘要文字不該當成對話內容送出去，
    /// 否則模型會以為那是自己說過的話。工具 id 照 Anthropic 的規則轉（別家的 id 可能不合格）。
    static func block(_ block: ContentBlock) -> AnthropicContentBlock? {
        switch block {
        case .text(let text):
            // 空文字塊會被拒絕。別家可能留下空的文字（例如 Gemini 掛簽章用的）
            return text.isEmpty ? nil : .text(text)
        case .toolCall(let call):
            return .toolUse(id: toolID(call.id), name: call.name, input: .object(call.input))
        case .toolResult(let result):
            return .toolResult(
                toolUseID: toolID(result.callID), content: result.content, isError: result.isError)
        case .reasoning:
            return nil
        }
    }

    /// Anthropic 的工具 id 只接受英數字、`_`、`-`，最長 64 字。
    /// 別家的 id 照這個規則轉；呼叫和結果用同一個規則，轉完還是配得起來。
    /// 本來就合格的 id 轉完不變（pi、OpenCode 都這樣做）。
    static func toolID(_ id: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        return String(String(id.map { allowed.contains($0) ? $0 : "_" }).prefix(64))
    }

    func response(from response: AnthropicResponse) -> ModelResponse {
        var content: [ContentBlock] = []
        var raw: [JSONValue?] = []
        for (wire, original) in zip(response.content, response.rawContent) {
            guard let block = contentBlock(from: wire) else { continue }
            content.append(block)
            raw.append(original)
        }
        return ModelResponse(
            content: content,
            raw: raw,
            stopReason: Self.stopReason(from: response.stopReason),
            rawStopReason: response.stopReason,
            usage: Self.usage(from: response.usage),
        )
    }

    /// 回應只會有 text、tool_use、thinking 和 redacted_thinking；
    /// 欄位不齊或不認得的型別直接略過，不要讓整則回應壞掉
    func contentBlock(from wire: AnthropicContentBlock) -> ContentBlock? {
        switch wire.type {
        case "text":
            guard let text = wire.text, !text.isEmpty else { return nil }
            return .text(text)
        case "tool_use":
            guard let id = wire.id, let name = wire.name else { return nil }
            return .toolCall(ToolCall(id: id, name: name, input: wire.input?.objectValue ?? [:]))
        case "thinking":
            // 簽章在原文裡，送回去時從原文拿
            return .reasoning(Reasoning(text: wire.thinking ?? ""))
        case "redacted_thinking":
            // 看不到內容，通用的那份只留一塊空的推理佔位置，加密的 data 在原文裡
            return .reasoning(Reasoning(text: ""))
        default:
            return nil
        }
    }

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
