import Foundation
import JudgeCore
import JudgeNet
import JudgeTestSupport
import Testing

@testable import TelegramKit

@Suite("TelegramChannel")
struct TelegramChannelTests {
    func makeChannel(_ transport: FakeTransport, allowed: Set<String> = ["42"]) -> TelegramChannel {
        TelegramChannel(token: "T", allowedUserIds: allowed, transport: transport, logger: .silent)
    }

    /// 只測轉換邏輯時不需要真的能連線
    func converter(allowed: Set<String> = ["42"]) -> TelegramChannel {
        TelegramChannel(token: "T", allowedUserIds: allowed, logger: .silent)
    }

    func update(userId: Int64 = 42, chatType: String = "private", text: String? = "你好", updateId: Int64 = 1)
        -> TelegramUpdate
    {
        TelegramUpdate(
            updateId: updateId,
            message: TelegramMessage(
                messageId: 7, text: text, from: TelegramUser(id: userId),
                chat: TelegramChat(id: 100, type: chatType)),
        )
    }

    @Test("白名單內的私訊會被轉成內部訊息")
    func acceptsAllowedPrivateMessage() {
        let incoming = converter().incoming(from: update())
        #expect(incoming == IncomingMessage(chatId: "100", userId: "42", text: "你好"))
    }

    @Test("白名單外的帳號被擋掉")
    func rejectsUnknownUser() {
        #expect(converter().incoming(from: update(userId: 99)) == nil)
    }

    @Test("群組訊息被擋掉")
    func rejectsGroupChat() {
        #expect(converter().incoming(from: update(chatType: "group")) == nil)
    }

    @Test("沒有文字的訊息（貼圖、照片）忽略")
    func ignoresNonText() {
        #expect(converter().incoming(from: update(text: nil)) == nil)
    }

    @Test("送訊息會打 sendMessage，帶上 chat_id 和內容")
    func sendsMessage() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":1}}"#)
        try await makeChannel(transport).send(chatId: "100", text: "嗨")
        let request = await transport.requests[0]
        #expect(request.url.path == "/botT/sendMessage")
        let body = try await transport.requestBody(0)
        #expect(body["chat_id"] == "100")
        #expect(body["text"] == "嗨")
    }

    @Test("超過長度上限會拆成多則")
    func splitsLongMessage() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":1}}"#)
        let text = String(repeating: "字", count: TelegramChannel.maxMessageLength + 10)
        try await makeChannel(transport).send(chatId: "100", text: text)
        #expect(await transport.requestCount == 2)
        let second = try await transport.requestBody(1)
        #expect(second["text"]?.stringValue?.count == 10)
    }

    @Test("API 回 ok:false 時報錯，訊息帶上原因")
    func reportsApiFailure() async throws {
        let transport = FakeTransport(json: #"{"ok":false,"description":"chat not found"}"#)
        do {
            try await makeChannel(transport).send(chatId: "100", text: "嗨")
            Issue.record("應該要丟錯")
        } catch let error as TelegramError {
            #expect("\(error)".contains("chat not found"))
        }
    }

    @Test("typing 會打 sendChatAction")
    func sendsTyping() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":true}"#)
        try await makeChannel(transport).typing(chatId: "100")
        #expect(await transport.requests[0].url.path == "/botT/sendChatAction")
    }

    @Test("長輪詢把 update 交給 handler，並推進 offset")
    func pollsAndAdvancesOffset() async throws {
        let transport = FakeTransport(replies: [
            .json(
                """
                {"ok":true,"result":[{"update_id":5,"message":{"message_id":1,"text":"一",
                "from":{"id":42},"chat":{"id":100,"type":"private"}}}]}
                """),
            .json(#"{"ok":true,"result":[]}"#),
        ])
        let channel = makeChannel(transport)
        let received = Received()
        let task = Task {
            try await channel.start { message in await received.add(message.text) }
        }
        // 等第二次輪詢送出，表示第一批已經處理完
        try await waitUntil { await transport.requestCount >= 2 }
        task.cancel()
        _ = try? await task.value

        #expect(await received.texts == ["一"])
        let second = try await transport.requestBody(1)
        #expect(second["offset"] == 6)
    }

    @Test("收訊息失敗會重試，不會讓迴圈結束")
    func retriesAfterPollingFailure() async throws {
        let transport = FakeTransport(replies: [
            .failure(HTTPError.transport(message: "斷線")),
            .json(#"{"ok":true,"result":[]}"#),
        ])
        let channel = TelegramChannel(
            token: "T", allowedUserIds: ["42"], transport: transport, retryDelay: .zero, logger: .silent)
        let task = Task { try await channel.start { _ in } }
        try await waitUntil { await transport.requestCount >= 2 }
        task.cancel()
        _ = try? await task.value
        #expect(await transport.requestCount >= 2)
    }
}

/// 等某個條件成立，超時就失敗
func waitUntil(
    timeout: Duration = .seconds(10), _ condition: @Sendable () async -> Bool,
) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("等待逾時")
}

actor Received {
    var texts: [String] = []
    func add(_ text: String) { texts.append(text) }
}
