import Foundation
import Foundry

/// 用戶傳來的一則訊息
public struct IncomingMessage: Sendable, Hashable {
    public var chatId: String
    public var userId: String
    public var text: String

    public init(chatId: String, userId: String, text: String) {
        self.chatId = chatId
        self.userId = userId
        self.text = text
    }
}

/// 通訊軟體（Telegram、之後可能有別的）。
public protocol Channel: Sendable {
    /// 持續接收訊息，正常情況不會結束。被取消時結束。
    func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws
    func send(chatId: String, text: String) async throws
    /// 顯示「正在輸入中」。效果只維持幾秒，呼叫端要定期重送；不支援的通訊軟體用預設的空實作。
    func typing(chatId: String) async throws
}

extension Channel {
    public func typing(chatId: String) async throws {}
}
