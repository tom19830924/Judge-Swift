import Foundation

// Telegram Bot API 的資料型別。只定義目前用得到的欄位。

public struct TelegramChat: Decodable, Sendable, Hashable {
    public var id: Int64
    /// private、group、supergroup、channel
    public var type: String

    public init(id: Int64, type: String) {
        self.id = id
        self.type = type
    }
}

public struct TelegramUser: Decodable, Sendable, Hashable {
    public var id: Int64

    public init(id: Int64) {
        self.id = id
    }
}

public struct TelegramMessage: Decodable, Sendable, Hashable {
    public var messageID: Int64
    /// 貼圖、照片這類訊息沒有文字
    public var text: String?
    public var from: TelegramUser?
    public var chat: TelegramChat

    public init(messageID: Int64, text: String? = nil, from: TelegramUser? = nil, chat: TelegramChat) {
        self.messageID = messageID
        self.text = text
        self.from = from
        self.chat = chat
    }

    enum CodingKeys: String, CodingKey {
        case messageID = "message_id"
        case text
        case from
        case chat
    }
}

public struct TelegramUpdate: Decodable, Sendable, Hashable {
    public var updateID: Int64
    public var message: TelegramMessage?

    public init(updateID: Int64, message: TelegramMessage? = nil) {
        self.updateID = updateID
        self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case updateID = "update_id"
        case message
    }
}

/// sendMessage 成功後回傳的訊息，目前只用得到 ID
public struct TelegramSentMessage: Decodable, Sendable, Hashable {
    public var messageID: Int64

    public init(messageID: Int64) {
        self.messageID = messageID
    }

    enum CodingKeys: String, CodingKey {
        case messageID = "message_id"
    }
}

/// 要註冊到輸入框旁邊的指令
public struct TelegramCommand: Encodable, Sendable, Hashable {
    public var command: String
    public var description: String

    public init(command: String, description: String) {
        self.command = command
        self.description = description
    }
}

/// Bot API 每個回應都包一層 ok / result / description
struct TelegramEnvelope<Result: Decodable>: Decodable {
    var ok: Bool
    var result: Result?
    var description: String?
}
