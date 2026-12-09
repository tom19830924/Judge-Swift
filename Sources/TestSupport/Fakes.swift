import Foundation
import Foundry
import JudgeKit

/// 測試用的假通訊軟體：記下送出的訊息，可以餵入預先排好的來訊。
public actor FakeChannel: Channel {
    public private(set) var sent: [(chatID: String, text: String, buttons: [ChoiceButton])] = []
    public private(set) var typingCount = 0
    /// 最後一次註冊的指令選單，沒註冊過是 nil
    public private(set) var commands: [Command]?
    /// 送出的狀態訊息，每則記錄它歷次的內容（含第一次送出的文字）
    public private(set) var statuses: [[String]] = []
    /// 跟 ``statuses`` 一一對應：每則狀態訊息歷次掛著的控制按鈕
    public private(set) var statusControls: [[[ControlAction]]] = []
    private var incoming: [IncomingMessage]

    public init(incoming: [IncomingMessage] = []) {
        self.incoming = incoming
    }

    public func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws {
        for message in incoming { await onMessage(message) }
        incoming = []
    }

    public func send(chatID: String, text: String, buttons: [ChoiceButton]) async throws {
        sent.append((chatID, text, buttons))
    }

    public func typing(chatID: String) async throws {
        typingCount += 1
    }

    public func setCommands(_ commands: [Command]) async throws {
        self.commands = commands
    }

    public func sendStatus(
        chatID: String, text: String, controls: [ControlAction]
    ) async throws -> StatusMessage {
        let index = statuses.count
        statuses.append([text])
        statusControls.append([controls])
        return StatusMessage { [weak self] updated, controls in
            await self?.appendStatus(at: index, updated, controls)
        }
    }

    private func appendStatus(at index: Int, _ text: String, _ controls: [ControlAction]) {
        guard statuses.indices.contains(index) else { return }
        statuses[index].append(text)
        statusControls[index].append(controls)
    }

    /// 刪掉的訊息編號
    public private(set) var deleted: [String] = []

    public func deleteMessage(chatID: String, messageID: String) async throws {
        deleted.append(messageID)
    }

    /// 送出的選單訊息，每則記錄它歷次的內容（含第一次送出的），編號是 "menu-0"、"menu-1"…
    public private(set) var menus: [[(text: String, rows: [[MenuButton]])]] = []

    public func sendMenu(chatID: String, text: String, rows: [[MenuButton]]) async throws -> MenuMessage {
        let index = menus.count
        menus.append([(text, rows)])
        return MenuMessage(id: "menu-\(index)") { [weak self] updated, rows in
            await self?.appendMenu(at: index, updated, rows)
        }
    }

    private func appendMenu(at index: Int, _ text: String, _ rows: [[MenuButton]]) {
        guard menus.indices.contains(index) else { return }
        menus[index].append((text, rows))
    }

    /// 每則狀態訊息最後顯示的內容
    public var finalStatuses: [String] { statuses.compactMap(\.last) }

    public var sentTexts: [String] { sent.map(\.text) }
    /// 每一則送出的訊息帶了哪些按鈕
    public var sentButtons: [[ChoiceButton]] { sent.map(\.buttons) }
    /// 每一則送出的訊息，按鈕上顯示的文字
    public var sentButtonLabels: [[String]] { sent.map { $0.buttons.map(\.label) } }
}

/// 測試用的假模型：按照排好的結果依序回答，並記下收到的請求。
public actor FakeModel: ModelClient {
    public enum Reply: Sendable {
        case text(String)
        case response(ModelResponse)
        case failure(any Error)

        /// 要求呼叫一個工具
        public static func toolCall(
            id: String = "call-1", _ name: String, _ input: [String: JSONValue] = [:],
        ) -> Reply {
            .response(
                ModelResponse(
                    content: [.toolCall(ToolCall(id: id, name: name, input: input))],
                    stopReason: .toolUse, rawStopReason: "tool_use"))
        }
    }

    public nonisolated let provider: String
    public nonisolated let model: String
    private var replies: [Reply]
    /// 回答之前先等多久。測「等模型回應的期間發生了什麼事」時調大一點；
    /// 用 Task.sleep，所以取消得掉。
    private let duration: Duration
    public private(set) var requests: [ModelRequest] = []

    public init(
        provider: String = "fake", model: String = "fake-model", replies: [Reply], duration: Duration = .zero,
    ) {
        self.provider = provider
        self.model = model
        self.replies = replies
        self.duration = duration
    }

    public init(model: String = "fake-model", reply: String) {
        self.init(model: model, replies: [.text(reply)])
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        requests.append(request)
        if duration > .zero { try await Task.sleep(for: duration) }
        guard !replies.isEmpty else {
            return ModelResponse(text: "（沒有預備的回應）", stopReason: .end)
        }
        switch replies.removeFirst() {
        case .text(let text): return ModelResponse(text: text, stopReason: .end)
        case .response(let response): return response
        case .failure(let error): throw error
        }
    }
}

/// 測試用的假工具：回傳排好的結果，並記下每次收到的參數。
public actor FakeTool: Tool {
    public enum Outcome: Sendable {
        case output(String)
        case failure(any Error)
    }

    public nonisolated let spec: ToolSpec
    /// 設成 true 模擬 ask 這類把球交還給用戶、跑完就結束一輪的工具
    public nonisolated let endsTurn: Bool
    private var outcomes: [Outcome]
    /// 跑多久才回來。測試長任務的行為（例如進度回報）時調大一點。
    private let duration: Duration
    public private(set) var calls: [[String: JSONValue]] = []
    /// 工具收到的環境，測試用來確認 Agent 有把問用戶的能力接上
    public private(set) var contexts: [ToolContext] = []

    public init(
        name: String = "fake_tool", outcomes: [Outcome], endsTurn: Bool = false,
        duration: Duration = .zero,
    ) {
        self.spec = ToolSpec(
            name: name, description: "測試用的工具",
            inputSchema: ToolSpec.objectSchema(["value": "任意值"]))
        self.outcomes = outcomes
        self.endsTurn = endsTurn
        self.duration = duration
    }

    public init(
        name: String = "fake_tool", output: String = "做好了", endsTurn: Bool = false,
        duration: Duration = .zero,
    ) {
        self.init(
            name: name, outcomes: [.output(output)], endsTurn: endsTurn, duration: duration)
    }

    /// log 會顯示這個，測試用來確認 Agent 有把工具自己的摘要印出來
    public nonisolated func summary(input: [String: JSONValue]) -> String? {
        input["value"]?.stringValue
    }

    public func run(input: [String: JSONValue], context: ToolContext) async throws -> String {
        calls.append(input)
        contexts.append(context)
        if duration > .zero { try await Task.sleep(for: duration) }
        guard !outcomes.isEmpty else { return "做好了" }
        switch outcomes.removeFirst() {
        case .output(let text): return text
        case .failure(let error): throw error
        }
    }
}

extension IncomingMessage {
    /// 模擬「用戶在 Telegram 打了一句話」送進來的訊息。
    ///
    /// 指令的辨識照 Telegram 的規則重現一次：斜線開頭、名稱只有英數和底線才算指令，
    /// 大小寫原樣保留。這裡只是替代品，真正的辨識在 `TelegramMessage.command`，
    /// 由 `TelegramChannelTests` 用實際的 entity 負責驗證。
    public static func typed(
        chatID: String = "1", userID: String = "42", text: String,
    ) -> IncomingMessage {
        IncomingMessage(chatID: chatID, userID: userID, text: text, command: command(in: text))
    }

    static func command(in text: String) -> CommandInvocation? {
        guard text.hasPrefix("/") else { return nil }
        let body = text.dropFirst()
        let name = body.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        guard !name.isEmpty, name.allSatisfy({ $0.isASCII }) else { return nil }
        let rest = body.dropFirst(name.count)
        return CommandInvocation(
            name: String(name), argument: rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

extension Message {
    /// 測試比對用：拿掉原文和來源，只比通用的內容。
    /// 模型的回覆存進對話時會標上是誰產生的，只想確認對話內容時用這個。
    public var untagged: Message { Message(role: role, content: content) }
}

extension [Message] {
    public var untagged: [Message] { map(\.untagged) }
}
