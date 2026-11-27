import Foundation
import Foundry
import HTTPKit

/// Telegram Bot API 的用戶端。用長輪詢收訊息，不需要公開網址。
/// 這是一個獨立的 SDK：不認識任何代理人的概念，換個專案也能直接用。
public struct TelegramClient: Sendable {
    /// Telegram 一則訊息上限 4096 字元，留一點餘裕
    public static let maxMessageLength = 4000

    public let baseUrl: String
    let token: String
    let client: JSONClient

    public init(
        token: String,
        transport: any HTTPTransport = URLSessionTransport(),
        baseUrl: String = "https://api.telegram.org",
    ) {
        self.token = token
        self.baseUrl = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
        self.client = JSONClient(transport: transport)
    }

    /// 長輪詢拿更新。offset 要填上次拿到的最大 updateId + 1，否則會重複收到。
    /// timeout 是掛在伺服器端等待的秒數，期間沒有新訊息就回空陣列。
    public func getUpdates(
        offset: Int64, timeout: Int = 30, allowedUpdates: [String] = ["message"],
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

    /// 送一則訊息。超過長度上限會自動拆成多則，回傳每一則的結果。
    @discardableResult
    public func sendMessage(chatId: String, text: String) async throws -> [TelegramSentMessage] {
        var sent: [TelegramSentMessage] = []
        for part in chunked(text, max: Self.maxMessageLength) where !part.isEmpty {
            sent.append(
                try await call(
                    "sendMessage", params: ["chat_id": .string(chatId), "text": .string(part)]))
        }
        return sent
    }

    /// 顯示「正在輸入中」。效果只維持幾秒，要定期重送。
    public func sendChatAction(chatId: String, action: String = "typing") async throws {
        let _: Bool = try await call(
            "sendChatAction", params: ["chat_id": .string(chatId), "action": .string(action)])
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
        guard let url = URL(string: "\(baseUrl)/bot\(token)/\(method)") else {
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
