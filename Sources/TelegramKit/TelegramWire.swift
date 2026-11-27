import Foundation

// Telegram Bot API 的線路格式。只定義第一版用得到的欄位。

struct TelegramEnvelope<Result: Decodable>: Decodable {
    var ok: Bool
    var result: Result?
    var description: String?
}

struct TelegramChat: Decodable {
    var id: Int64
    var type: String
}

struct TelegramUser: Decodable {
    var id: Int64
}

struct TelegramMessage: Decodable {
    var messageId: Int64
    var text: String?
    var from: TelegramUser?
    var chat: TelegramChat

    enum CodingKeys: String, CodingKey {
        case messageId = "message_id"
        case text
        case from
        case chat
    }
}

struct TelegramUpdate: Decodable {
    var updateId: Int64
    var message: TelegramMessage?

    enum CodingKeys: String, CodingKey {
        case updateId = "update_id"
        case message
    }
}

struct SentMessage: Decodable {
    var messageId: Int64

    enum CodingKeys: String, CodingKey {
        case messageId = "message_id"
    }
}
