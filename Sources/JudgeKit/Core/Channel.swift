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
    func send(chatID: String, text: String) async throws
    /// 顯示「正在輸入中」。效果只維持幾秒，呼叫端要定期重送；不支援的通訊軟體用預設的空實作。
    func typing(chatID: String) async throws
}

extension Channel {
    public func typing(chatID: String) async throws {}
}
