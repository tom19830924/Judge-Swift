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

/// 通訊軟體（Telegram、之後可能有別的）。
public protocol Channel: Sendable {
    /// 持續接收訊息，正常情況不會結束。被取消時結束。
    func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws
    /// 送一則訊息。`buttons` 是掛在訊息下方的選項按鈕，按下去等同用戶把那段文字打出來傳送；
    /// 不支援按鈕的通訊軟體忽略它、只送文字即可。
    func send(chatID: String, text: String, buttons: [String]) async throws
    /// 顯示「正在輸入中」。效果只維持幾秒，呼叫端要定期重送；不支援的通訊軟體用預設的空實作。
    func typing(chatID: String) async throws
}

extension Channel {
    /// 不帶按鈕的簡便寫法。協定的方法不能有預設參數值，所以另外補一個。
    public func send(chatID: String, text: String) async throws {
        try await send(chatID: chatID, text: text, buttons: [])
    }

    public func typing(chatID: String) async throws {}
}
