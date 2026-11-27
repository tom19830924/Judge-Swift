import Foundation
import Foundry
import HTTPKit
import TelegramKit
import TestSupport
import Testing

@testable import JudgeKit

@Suite("Telegram 轉接器")
struct TelegramChannelTests {
    func makeChannel(
        _ transport: FakeTransport, allowed: Set<String> = ["42"], retryDelay: Duration = .zero,
    ) -> TelegramChannel {
        TelegramChannel(
            client: TelegramClient(token: "T", transport: transport),
            allowedUserIDs: allowed,
            retryDelay: retryDelay,
            logger: .silent,
        )
    }

    /// 只測轉換邏輯時不需要真的能連線
    func converter(allowed: Set<String> = ["42"]) -> TelegramChannel {
        TelegramChannel(client: TelegramClient(token: "T"), allowedUserIDs: allowed, logger: .silent)
    }

    func update(
        userID: Int64 = 42, chatType: String = "private", text: String? = "你好", updateID: Int64 = 1
    )
        -> TelegramUpdate
    {
        TelegramUpdate(
            updateID: updateID,
            message: TelegramMessage(
                messageID: 7, text: text, from: TelegramUser(id: userID),
                chat: TelegramChat(id: 100, type: chatType)),
        )
    }

    @Test("白名單內的私訊會被轉成內部訊息")
    func acceptsAllowedPrivateMessage() {
        #expect(
            converter().incoming(from: update())
                == IncomingMessage(chatID: "100", userID: "42", text: "你好"))
    }

    @Test("白名單外的帳號被擋掉")
    func rejectsUnknownUser() {
        #expect(converter().incoming(from: update(userID: 99)) == nil)
    }

    @Test("群組訊息被擋掉")
    func rejectsGroupChat() {
        #expect(converter().incoming(from: update(chatType: "group")) == nil)
    }

    @Test("沒有文字的訊息（貼圖、照片）忽略")
    func ignoresNonText() {
        #expect(converter().incoming(from: update(text: nil)) == nil)
    }

    @Test("送訊息會轉給 SDK")
    func sendsMessage() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":1}}"#)
        try await makeChannel(transport).send(chatID: "100", text: "嗨")
        #expect(await transport.requests[0].url.path == "/botT/sendMessage")
    }

    @Test("typing 會轉給 SDK")
    func sendsTyping() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":true}"#)
        try await makeChannel(transport).typing(chatID: "100")
        #expect(await transport.requests[0].url.path == "/botT/sendChatAction")
    }

    @Test("長輪詢把訊息交給 handler，並推進 offset")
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
        let task = Task { try await channel.start { await received.add($0.text) } }
        // 等第二次輪詢送出，表示第一批已經處理完
        try await waitUntil { await transport.requestCount >= 2 }
        task.cancel()
        _ = try? await task.value

        #expect(await received.texts == ["一"])
        #expect(try await transport.requestBody(1)["offset"] == 6)
    }

    @Test("收訊息失敗會重試，不會讓迴圈結束")
    func retriesAfterPollingFailure() async throws {
        let transport = FakeTransport(replies: [
            .failure(HTTPError.transport(message: "斷線")),
            .json(#"{"ok":true,"result":[]}"#),
        ])
        let channel = makeChannel(transport)
        let task = Task { try await channel.start { _ in } }
        try await waitUntil { await transport.requestCount >= 2 }
        task.cancel()
        _ = try? await task.value
        #expect(await transport.requestCount >= 2)
    }
}

@Suite("Telegram 通訊軟體定義")
struct TelegramChannelProviderTests {
    let definition = TelegramChannelProvider.definition

    @Test("照定義建得出通訊軟體")
    func createsChannel() throws {
        let settings = try definition.fields.resolve(
            stored: ["allowedUserIds": "42, 43"], secrets: ["TELEGRAM_BOT_TOKEN": "T"], owner: "Telegram")
        _ = try definition.create(settings, .silent)
    }

    @Test("白名單是空字串時報錯")
    func rejectsEmptyAllowList() throws {
        let settings = try definition.fields.resolve(
            stored: ["allowedUserIds": " , "], secrets: ["TELEGRAM_BOT_TOKEN": "T"], owner: "Telegram")
        #expect(throws: MissingSettings.self) { _ = try definition.create(settings, .silent) }
    }

    @Test("缺 bot token 時報錯")
    func requiresToken() {
        #expect(throws: MissingSettings.self) {
            _ = try definition.fields.resolve(
                stored: ["allowedUserIds": "42"], secrets: [:], owner: "Telegram")
        }
    }
}

/// 等某個條件成立，超時就失敗
func waitUntil(timeout: Duration = .seconds(10), _ condition: @Sendable () async -> Bool) async throws {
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
