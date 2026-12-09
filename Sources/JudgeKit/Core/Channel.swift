import Foundation
import Foundry

/// 用戶傳來的一則訊息
public struct IncomingMessage: Sendable, Hashable {
    public var chatID: String
    public var userID: String
    public var text: String
    /// 不是打字，而是按了狀態訊息上的控制按鈕。有值時 `text` 沒有意義。
    public var control: ControlAction?
    /// 這則訊息是一句指令。有值時不交給模型，直接走指令的分支。
    ///
    /// 認定的責任在通訊軟體那一側：Telegram 自己會標出哪一段是指令，
    /// 用 `/` 開頭去猜會跟它的規則對不上（`/你好` 它不算指令、句中的 `/tmp` 也不算）。
    public var command: CommandInvocation?
    /// 不是打字，而是按了選單訊息上的按鈕。有值時 `text` 沒有意義，交給開這份選單的指令處理
    public var menu: MenuPress?
    /// 用戶打字傳來的這則訊息的編號（例如要刪掉貼了 key 的訊息）。按鈕事件沒有
    public var messageID: String?

    public init(
        chatID: String, userID: String, text: String, control: ControlAction? = nil,
        command: CommandInvocation? = nil, menu: MenuPress? = nil, messageID: String? = nil,
    ) {
        self.chatID = chatID
        self.userID = userID
        self.text = text
        self.control = control
        self.command = command
        self.menu = menu
        self.messageID = messageID
    }
}

/// 選單上的一顆按鈕。
///
/// 跟 ``ChoiceButton`` 不同：選項按鈕按下去等同用戶打字、會進對話；選單按鈕按下去以
/// ``IncomingMessage/menu`` 送回來，交給開這份選單的指令（例如 `/models`），不經過模型。
/// `data` 的開頭是指令名稱加冒號（`models:c3`），用來找回是哪個指令開的。
public struct MenuButton: Sendable, Hashable {
    public var label: String
    public var data: String

    public init(label: String, data: String) {
        self.label = label
        self.data = data
    }
}

/// 按了選單上的哪一顆按鈕
public struct MenuPress: Sendable, Hashable {
    /// 選單那則訊息的編號，用來判斷按的是不是最新那份選單
    public var messageID: String
    public var data: String

    public init(messageID: String, data: String) {
        self.messageID = messageID
        self.data = data
    }
}

/// 一則可以原地改寫的選單訊息：換頁、接著問下一題都改寫同一則，不會一直冒出新訊息。
public struct MenuMessage: Sendable {
    /// 訊息的編號，跟 ``MenuPress/messageID`` 對得上
    public var id: String
    /// 改寫文字和按鈕，一列一個陣列；給空的就把按鈕收掉。失敗不該中斷指令，所以不丟錯
    public var update: @Sendable (_ text: String, _ rows: [[MenuButton]]) async -> Void

    public init(
        id: String, update: @escaping @Sendable (_ text: String, _ rows: [[MenuButton]]) async -> Void
    ) {
        self.id = id
        self.update = update
    }
}

/// 用戶打出來的一句指令：指令名加上後面剩下的文字。
///
/// 大小寫原樣保留，不做正規化：`/New` 就是打錯，該回「不認識的指令」。
/// 在 Telegram 輸入框打 `/` 會跳出選單，點選送出的一定是對的。
public struct CommandInvocation: Sendable, Hashable {
    /// 指令名，不含開頭的斜線
    public var name: String
    /// 指令名之後的文字，前後空白已經去掉
    public var argument: String

    public init(name: String, argument: String = "") {
        self.name = name
        self.argument = argument
    }
}

/// 推論期間掛在狀態訊息上的控制按鈕。
///
/// 跟 ``ChoiceButton`` 分開：選項按下去等同用戶打字，會進到對話裡；
/// 控制按鈕是對代理人本身下的命令，不經過模型，也不該被當成一句話。
/// 打字永遠只是插話，要模型理解和配合；控制按鈕才是保證有效的那一條路。
public enum ControlAction: String, Sendable, Hashable, CaseIterable {
    /// 中止正在跑的這一輪，相當於 Claude Code 的 Esc
    case stop

    /// 按鈕上顯示的文字
    public var label: String {
        switch self {
        case .stop: return "⏹ 停止"
        }
    }
}

/// 掛在訊息下方的一個選項按鈕。
///
/// 顯示的文字和按下去送出的內容分開：清單類的選項要顯示完整標籤（標題、時間、則數），
/// 但實際要送出的是短指令（例如 `/resume 2`），而送出的內容還受通訊軟體的長度限制。
public struct ChoiceButton: Sendable, Hashable {
    /// 按鈕上顯示的文字
    public var label: String
    /// 按下去等同用戶打出來傳送的文字
    public var payload: String

    public init(label: String, payload: String) {
        self.label = label
        self.payload = payload
    }

    /// 顯示和送出的內容一樣，例如 ask 工具的選項
    public init(_ text: String) {
        self.init(label: text, payload: text)
    }
}

/// 輸入框旁邊的指令選單裡的一項。
public struct Command: Sendable, Hashable {
    /// 不含斜線的名稱，例如 `new`
    public var name: String
    /// 選單上顯示的一行說明
    public var description: String

    public init(name: String, description: String) {
        self.name = name
        self.description = description
    }

    /// 用戶實際要打的字
    public var slashed: String { "/" + name }
}

/// 一則可以持續改寫的狀態訊息。
///
/// 長任務期間用來回報進度：訊息原地更新，不會每次都送新的一則把對話灌爆。
/// 不支援改寫的通訊軟體用 ``StatusMessage/unsupported``，呼叫端不必分兩套寫法。
public struct StatusMessage: Sendable {
    /// 把訊息改寫成新的內容，連同底下的控制按鈕；給空的就把按鈕收掉。
    /// 每次都要給：有些通訊軟體改寫文字時沒帶按鈕就會把按鈕拿掉。
    /// 失敗不該中斷任務，所以不丟錯。
    public var update: @Sendable (_ text: String, _ controls: [ControlAction]) async -> Void

    public init(update: @escaping @Sendable (_ text: String, _ controls: [ControlAction]) async -> Void) {
        self.update = update
    }

    /// 什麼都不做的狀態訊息，給不支援改寫的通訊軟體用
    public static let unsupported = StatusMessage { _, _ in }
}

/// 通訊軟體（Telegram、之後可能有別的）。
public protocol Channel: Sendable {
    /// 持續接收訊息，正常情況不會結束。被取消時結束。
    func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws
    /// 送一則訊息。`buttons` 是掛在訊息下方的選項按鈕，按下去等同用戶把 payload 打出來傳送；
    /// 不支援按鈕的通訊軟體忽略它、只送文字即可。
    func send(chatID: String, text: String, buttons: [ChoiceButton]) async throws
    /// 顯示「正在輸入中」。效果只維持幾秒，呼叫端要定期重送；不支援的通訊軟體用預設的空實作。
    func typing(chatID: String) async throws
    /// 設定輸入框旁邊的指令選單。整份覆蓋，所以送出目前支援的清單就會蓋掉上一版留下的舊指令。
    /// 不支援選單的通訊軟體用預設的空實作。
    func setCommands(_ commands: [Command]) async throws
    /// 送一則之後可以改寫的狀態訊息，回傳改寫的手把。`controls` 是掛在底下的控制按鈕，
    /// 按下去會以 ``IncomingMessage/control`` 送回來；不支援按鈕的通訊軟體忽略它。
    /// 不支援改寫的通訊軟體用預設實作，回傳 ``StatusMessage/unsupported``。
    func sendStatus(chatID: String, text: String, controls: [ControlAction]) async throws -> StatusMessage
    /// 送一則之後可以原地改寫的選單訊息，按鈕按下去會以 ``IncomingMessage/menu`` 送回來。
    /// 不支援按鈕的通訊軟體用預設實作：只送文字，改寫也只是再送一則。
    func sendMenu(chatID: String, text: String, rows: [[MenuButton]]) async throws -> MenuMessage
    /// 刪掉一則訊息（例如用戶貼了 key 的那則）。不支援的通訊軟體用預設的空實作
    func deleteMessage(chatID: String, messageID: String) async throws
}

extension Channel {
    /// 不帶按鈕的簡便寫法。協定的方法不能有預設參數值，所以另外補一個。
    public func send(chatID: String, text: String) async throws {
        try await send(chatID: chatID, text: text, buttons: [])
    }

    public func typing(chatID: String) async throws {}

    public func setCommands(_ commands: [Command]) async throws {}

    public func sendStatus(
        chatID: String, text: String, controls: [ControlAction]
    ) async throws -> StatusMessage {
        .unsupported
    }

    public func deleteMessage(chatID: String, messageID: String) async throws {}

    public func sendMenu(chatID: String, text: String, rows: [[MenuButton]]) async throws -> MenuMessage {
        try await send(chatID: chatID, text: text)
        return MenuMessage(id: "") { updated, _ in try? await self.send(chatID: chatID, text: updated) }
    }
}
