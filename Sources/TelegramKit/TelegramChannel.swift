import Foundation
import JudgeCore
import JudgeNet

/// Telegram 通訊軟體。用長輪詢（getUpdates）收訊息，不需要公開網址。
public struct TelegramChannel: Channel {
    /// Telegram 一則訊息上限 4096 字元，留一點餘裕
    public static let maxMessageLength = 4000
    /// 長輪詢掛在伺服器端的秒數
    static let pollSeconds = 30

    let token: String
    /// 只處理這些帳號的私訊。這是唯一的門，因為任何人都找得到這個 bot。
    let allowedUserIds: Set<String>
    let client: JSONClient
    let baseUrl: String
    /// 收訊息失敗後等多久再試
    let retryDelay: Duration

    public init(
        token: String,
        allowedUserIds: Set<String>,
        transport: any HTTPTransport = URLSessionTransport(),
        baseUrl: String = "https://api.telegram.org",
        retryDelay: Duration = .seconds(3),
    ) {
        self.token = token
        self.allowedUserIds = allowedUserIds
        // 送訊息失敗由呼叫端決定要不要重試，這層只重試暫時性錯誤
        self.client = JSONClient(transport: transport)
        self.baseUrl = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
        self.retryDelay = retryDelay
    }

    public func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws {
        var offset: Int64 = 0
        while true {
            try Task.checkCancellation()
            do {
                let updates: [TelegramUpdate] = try await call(
                    "getUpdates",
                    params: [
                        "offset": .int(Int(offset)),
                        "timeout": .int(Self.pollSeconds),
                        "allowed_updates": .array([.string("message")]),
                    ],
                    timeout: Double(Self.pollSeconds) + 30,
                )
                for update in updates {
                    offset = update.updateId + 1
                    guard let incoming = Self.incoming(from: update, allowedUserIds: allowedUserIds) else { continue }
                    await onMessage(incoming)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                FileHandle.standardError.write(
                    Data("Telegram 收訊息失敗，重試中：\(errorMessage(error))\n".utf8))
                try await Task.sleep(for: retryDelay)
            }
        }
    }

    public func send(chatId: String, text: String) async throws {
        for part in chunked(text, max: Self.maxMessageLength) where !part.isEmpty {
            let _: SentMessage = try await call(
                "sendMessage",
                params: ["chat_id": .string(chatId), "text": .string(part)],
            )
        }
    }

    public func typing(chatId: String) async throws {
        let _: Bool = try await call(
            "sendChatAction",
            params: ["chat_id": .string(chatId), "action": .string("typing")],
        )
    }

    /// 把一筆 update 轉成內部訊息；不該處理的（非私訊、不在白名單、沒有文字）回 nil
    static func incoming(from update: TelegramUpdate, allowedUserIds: Set<String>) -> IncomingMessage? {
        guard let message = update.message, let text = message.text, let from = message.from else { return nil }
        let userId = String(from.id)
        guard message.chat.type == "private", allowedUserIds.contains(userId) else {
            FileHandle.standardError.write(Data("忽略：帳號 \(userId)，聊天類型 \(message.chat.type)\n".utf8))
            return nil
        }
        return IncomingMessage(chatId: String(message.chat.id), userId: userId, text: text)
    }

    func call<Result: Decodable>(
        _ method: String,
        params: [String: JSONValue],
        timeout: TimeInterval = 60,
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

public enum TelegramError: Error, CustomStringConvertible {
    case apiFailed(method: String, description: String)

    public var description: String {
        switch self {
        case .apiFailed(let method, let description): return "Telegram \(method) 失敗：\(description)"
        }
    }
}
