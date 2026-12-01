import Foundation
import Foundry

/// 用戶傳來的一則訊息
public struct IncomingMessage: Sendable, Hashable {
    public var chatID: String
    public var userID: String
    public var text: String

    public init(chatID: String, userID: String, text: String) {
        self.chatID = chatID
        self.userID = userID
        self.text = text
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
}

extension Channel {
    /// 不帶按鈕的簡便寫法。協定的方法不能有預設參數值，所以另外補一個。
    public func send(chatID: String, text: String) async throws {
        try await send(chatID: chatID, text: text, buttons: [])
    }

    public func typing(chatID: String) async throws {}

    public func setCommands(_ commands: [Command]) async throws {}
}
