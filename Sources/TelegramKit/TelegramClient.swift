import Foundation
import Foundry
import HTTPKit

/// Telegram Bot API 的用戶端。用長輪詢收訊息，不需要公開網址。
/// 這是一個獨立的 SDK：不認識任何代理人的概念，換個專案也能直接用。
public struct TelegramClient: Sendable {
    /// Telegram 一則訊息上限 4096 字元，留一點餘裕
    public static let maxMessageLength = 4000

    public let baseURL: String
    let token: String
    let client: JSONClient

    public init(
        token: String,
        transport: any HTTPTransport = URLSessionTransport(),
        baseURL: String = "https://api.telegram.org",
    ) {
        self.token = token
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.client = JSONClient(transport: transport)
    }

    /// 長輪詢拿更新。offset 要填上次拿到的最大 updateID + 1，否則會重複收到。
    /// timeout 是掛在伺服器端等待的秒數，期間沒有新訊息就回空陣列。
    public func getUpdates(
        offset: Int64, timeout: Int = 30,
        allowedUpdates: [String] = ["message", "callback_query"],
    ) async throws -> [TelegramUpdate] {
        try await call(
            "getUpdates",
            params: [
                "offset": .int(Int(offset)),
                "timeout": .int(timeout),
                "allowed_updates": .array(allowedUpdates.map { .string($0) }),
            ],
            // 比伺服器端的等待多留一點，免得自己先逾時
            timeout: TimeInterval(timeout) + 30,
        )
    }

    /// 這個 bot 自己的資料。token 不對時 Telegram 回 401，所以也拿來檢查 token 能不能用。
    public func getMe() async throws -> TelegramUser {
        try await call("getMe", params: [:])
    }

    /// 送一則訊息。超過長度上限會自動拆成多則，回傳每一則的結果。
    /// `replyMarkup` 的按鈕在拆成多則時只掛在最後一則，按鈕才會跟在完整內容的結尾。
    /// `disableNotification` 用在狀態回報這類訊息：照常顯示，但手機不會響。
    @discardableResult
    public func sendMessage(
        chatID: String, text: String, replyMarkup: InlineKeyboardMarkup? = nil,
        disableNotification: Bool = false,
    ) async throws -> [TelegramSentMessage] {
        var sent: [TelegramSentMessage] = []
        let parts = text.chunked(max: Self.maxMessageLength).filter { !$0.isEmpty }
        for (index, part) in parts.enumerated() {
            var params: [String: JSONValue] = ["chat_id": .string(chatID), "text": .string(part)]
            if let replyMarkup, index == parts.count - 1 {
                params["reply_markup"] = replyMarkup.json
            }
            if disableNotification { params["disable_notification"] = .bool(true) }
            sent.append(try await call("sendMessage", params: params))
        }
        return sent
    }

    /// 回報已收到按鈕事件。不呼叫的話用戶手機上的按鈕會一直轉圈。
    public func answerCallbackQuery(id: String) async throws {
        let _: Bool = try await call(
            "answerCallbackQuery", params: ["callback_query_id": .string(id)])
    }

    /// 改寫既有訊息的文字。`replyMarkup` 給空的按鈕組就會把按鈕移掉。
    public func editMessageText(
        chatID: String, messageID: Int64, text: String,
        replyMarkup: InlineKeyboardMarkup? = .empty,
    ) async throws {
        var params: [String: JSONValue] = [
            "chat_id": .string(chatID),
            "message_id": .int(Int(messageID)),
            "text": .string(text),
        ]
        if let replyMarkup { params["reply_markup"] = replyMarkup.json }
        // 回傳可能是訊息也可能是 true（內容沒變時），兩種都不看
        let _: JSONValue = try await call("editMessageText", params: params)
    }

    /// 只換掉訊息底下的按鈕，文字不動。給空的就把按鈕收掉
    public func editMessageReplyMarkup(
        chatID: String, messageID: Int64, replyMarkup: InlineKeyboardMarkup,
    ) async throws {
        let params: [String: JSONValue] = [
            "chat_id": .string(chatID),
            "message_id": .int(Int(messageID)),
            "reply_markup": replyMarkup.json,
        ]
        let _: JSONValue = try await call("editMessageReplyMarkup", params: params)
    }

    /// 刪掉一則訊息。私訊裡 bot 可以刪自己的訊息，也可以刪用戶傳來的（48 小時內）
    public func deleteMessage(chatID: String, messageID: Int64) async throws {
        let params: [String: JSONValue] = ["chat_id": .string(chatID), "message_id": .int(Int(messageID))]
        let _: Bool = try await call("deleteMessage", params: params)
    }

    /// 顯示「正在輸入中」。效果只維持幾秒，要定期重送。
    public func sendChatAction(chatID: String, action: String = "typing") async throws {
        let _: Bool = try await call(
            "sendChatAction", params: ["chat_id": .string(chatID), "action": .string(action)])
    }

    /// 註冊輸入框旁邊的指令選單。送空陣列就是清掉。
    public func setMyCommands(_ commands: [TelegramCommand]) async throws {
        let encoded = commands.map {
            JSONValue.object(["command": .string($0.command), "description": .string($0.description)])
        }
        let _: Bool = try await call("setMyCommands", params: ["commands": .array(encoded)])
    }

    func call<Result: Decodable>(
        _ method: String, params: [String: JSONValue], timeout: TimeInterval = 60,
    ) async throws -> Result {
        guard let url = URL(string: "\(baseURL)/bot\(token)/\(method)") else {
            throw HTTPError.transport(message: "Telegram 網址組不出來：\(method)")
        }
        let request = HTTPRequest(
            method: "POST",
            url: url,
            headers: ["content-type": "application/json"],
            body: try JSONClient.jsonBody(JSONValue.object(params)),
            timeout: timeout,
        )
        let envelope: TelegramEnvelope<Result> = try await client.send(request)
        guard envelope.ok, let result = envelope.result else {
            throw TelegramError.apiFailed(method: method, description: envelope.description ?? "未知原因")
        }
        return result
    }
}

public enum TelegramError: DescribedError {
    /// API 回了 ok: false
    case apiFailed(method: String, description: String)

    public var message: String {
        switch self {
        case .apiFailed(let method, let description): return "Telegram \(method) 失敗：\(description)"
        }
    }
}
