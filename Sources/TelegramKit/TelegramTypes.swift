import Foundation
import Foundry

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

/// 用戶按下 inline 按鈕後送來的事件。
/// `data` 是當初掛在按鈕上的 callback_data；`message` 是按鈕所在的那則訊息。
public struct TelegramCallbackQuery: Decodable, Sendable, Hashable {
    public var id: String
    public var from: TelegramUser
    public var message: TelegramMessage?
    public var data: String?

    public init(
        id: String, from: TelegramUser, message: TelegramMessage? = nil, data: String? = nil
    ) {
        self.id = id
        self.from = from
        self.message = message
        self.data = data
    }
}

public struct TelegramUpdate: Decodable, Sendable, Hashable {
    public var updateID: Int64
    public var message: TelegramMessage?
    public var callbackQuery: TelegramCallbackQuery?

    public init(
        updateID: Int64, message: TelegramMessage? = nil,
        callbackQuery: TelegramCallbackQuery? = nil,
    ) {
        self.updateID = updateID
        self.message = message
        self.callbackQuery = callbackQuery
    }

    enum CodingKeys: String, CodingKey {
        case updateID = "update_id"
        case message
        case callbackQuery = "callback_query"
    }
}

/// 掛在訊息下方的一顆按鈕。按下去會送回 `callbackData`，不會佔住輸入法鍵盤。
public struct InlineKeyboardButton: Sendable, Hashable {
    /// Telegram 規定 callback_data 最多 64 bytes（UTF-8）
    public static let maxCallbackDataBytes = 64

    public var text: String
    public var callbackData: String

    public init(text: String, callbackData: String) {
        self.text = text
        self.callbackData = callbackData
    }

    var json: JSONValue {
        ["text": .string(text), "callback_data": .string(callbackData)]
    }
}

/// 一整組 inline 按鈕，外層是列、內層是同一列裡的按鈕。
/// 空的 `rows` 代表移除按鈕（editMessageText 送這個就會把按鈕清掉）。
public struct InlineKeyboardMarkup: Sendable, Hashable {
    public static let empty = InlineKeyboardMarkup(rows: [])

    public var rows: [[InlineKeyboardButton]]

    public init(rows: [[InlineKeyboardButton]]) {
        self.rows = rows
    }

    /// 一列一顆，手機上最好按
    public init(oneButtonPerRow buttons: [InlineKeyboardButton]) {
        self.init(rows: buttons.map { [$0] })
    }

    var json: JSONValue {
        ["inline_keyboard": .array(rows.map { .array($0.map(\.json)) })]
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
