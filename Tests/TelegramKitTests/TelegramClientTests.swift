import Foundation
import Foundry
import HTTPKit
import TestSupport
import Testing

@testable import TelegramKit

@Suite("TelegramClient")
struct TelegramClientTests {
    func makeClient(_ transport: FakeTransport) -> TelegramClient {
        TelegramClient(token: "T", transport: transport)
    }

    let okMessage = #"{"ok":true,"result":{"message_id":1}}"#

    @Test("getMe 拿到 bot 自己的 id 和 username")
    func getsMe() async throws {
        let transport = FakeTransport(
            json: #"{"ok":true,"result":{"id":7,"is_bot":true,"username":"judge_bot"}}"#)
        let me = try await makeClient(transport).getMe()
        #expect(me == TelegramUser(id: 7, username: "judge_bot"))
        #expect(await transport.requests[0].url.path == "/botT/getMe")
    }

    @Test("刪除訊息、只換按鈕會打對應的 API")
    func deletesAndEditsMarkup() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":true}"#)
        let client = makeClient(transport)
        try await client.deleteMessage(chatID: "100", messageID: 5)
        try await client.editMessageReplyMarkup(chatID: "100", messageID: 6, replyMarkup: .empty)
        #expect(await transport.requests[0].url.path == "/botT/deleteMessage")
        #expect(try await transport.requestBody(0)["message_id"] == 5)
        #expect(await transport.requests[1].url.path == "/botT/editMessageReplyMarkup")
        #expect(try await transport.requestBody(1)["reply_markup"] == ["inline_keyboard": []])
    }

    @Test("送訊息會打 sendMessage，帶上 chat_id 和內容")
    func sendsMessage() async throws {
        let transport = FakeTransport(json: okMessage)
        try await makeClient(transport).sendMessage(chatID: "100", text: "嗨")
        let request = await transport.requests[0]
        #expect(request.url.path == "/botT/sendMessage")
        #expect(request.method == "POST")
        let body = try await transport.requestBody(0)
        #expect(body["chat_id"] == "100")
        #expect(body["text"] == "嗨")
    }

    @Test("超過長度上限會拆成多則")
    func splitsLongMessage() async throws {
        let transport = FakeTransport(json: okMessage)
        let text = String(repeating: "字", count: TelegramClient.maxMessageLength + 10)
        let sent = try await makeClient(transport).sendMessage(chatID: "100", text: text)
        #expect(sent.count == 2)
        let second = try await transport.requestBody(1)
        #expect(second["text"]?.stringValue?.count == 10)
    }

    @Test("API 回 ok:false 時報錯，訊息帶上原因")
    func reportsApiFailure() async throws {
        let transport = FakeTransport(json: #"{"ok":false,"description":"chat not found"}"#)
        do {
            try await makeClient(transport).sendMessage(chatID: "100", text: "嗨")
            Issue.record("應該要丟錯")
        } catch let error as TelegramError {
            #expect(error.message.contains("chat not found"))
            #expect(error.message.contains("sendMessage"))
        }
    }

    @Test("typing 會打 sendChatAction")
    func sendsTyping() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":true}"#)
        try await makeClient(transport).sendChatAction(chatID: "100")
        #expect(await transport.requests[0].url.path == "/botT/sendChatAction")
        #expect(try await transport.requestBody(0)["action"] == "typing")
    }

    @Test("getUpdates 帶上 offset 和等待秒數")
    func getsUpdates() async throws {
        let transport = FakeTransport(
            json: """
                {"ok":true,"result":[{"update_id":5,"message":{"message_id":1,"text":"一",
                "from":{"id":42},"chat":{"id":100,"type":"private"}}}]}
                """)
        let updates = try await makeClient(transport).getUpdates(offset: 3, timeout: 10)
        #expect(updates.count == 1)
        #expect(updates[0].updateID == 5)
        #expect(updates[0].message?.text == "一")
        #expect(updates[0].message?.chat.id == 100)

        let body = try await transport.requestBody(0)
        #expect(body["offset"] == 3)
        #expect(body["timeout"] == 10)
        #expect(body["allowed_updates"] == .array(["message", "callback_query"]))
    }

    @Test("按鈕掛在訊息下方，拆成多則時只掛最後一則")
    func sendsInlineKeyboard() async throws {
        let transport = FakeTransport(json: okMessage)
        let text = String(repeating: "字", count: TelegramClient.maxMessageLength + 10)
        try await makeClient(transport).sendMessage(
            chatID: "100", text: text,
            replyMarkup: InlineKeyboardMarkup(oneButtonPerRow: [
                InlineKeyboardButton(text: "是", callbackData: "是")
            ]))
        #expect(try await transport.requestBody(0)["reply_markup"] == nil)
        let keyboard = try await transport.requestBody(1)["reply_markup"]?["inline_keyboard"]
        #expect(keyboard == .array([.array([["text": "是", "callback_data": "是"]])]))
    }

    @Test("answerCallbackQuery 帶上事件 ID")
    func answersCallbackQuery() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":true}"#)
        try await makeClient(transport).answerCallbackQuery(id: "cb-1")
        #expect(await transport.requests[0].url.path == "/botT/answerCallbackQuery")
        #expect(try await transport.requestBody(0)["callback_query_id"] == "cb-1")
    }

    @Test("editMessageText 預設送空的按鈕組，把按鈕清掉")
    func editsMessageAndClearsButtons() async throws {
        let transport = FakeTransport(json: okMessage)
        try await makeClient(transport).editMessageText(chatID: "100", messageID: 7, text: "改好了")
        let body = try await transport.requestBody(0)
        #expect(await transport.requests[0].url.path == "/botT/editMessageText")
        #expect(body["message_id"] == 7)
        #expect(body["text"] == "改好了")
        #expect(body["reply_markup"]?["inline_keyboard"] == .array([]))
    }

    @Test("長輪詢的逾時比伺服器端多留餘裕")
    func allowsSlackOnTimeout() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":[]}"#)
        _ = try await makeClient(transport).getUpdates(offset: 0, timeout: 30)
        #expect(await transport.requests[0].timeout > 30)
    }

    @Test("註冊指令選單")
    func setsCommands() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":true}"#)
        try await makeClient(transport).setMyCommands([
            TelegramCommand(command: "new", description: "開始新對話")
        ])
        let body = try await transport.requestBody(0)
        #expect(body["commands"]?.arrayValue?[0]["command"] == "new")
        #expect(body["commands"]?.arrayValue?[0]["description"] == "開始新對話")
    }

    @Test("網址結尾的斜線會去掉")
    func trimsBaseUrl() {
        #expect(TelegramClient(token: "T", baseURL: "https://x/").baseURL == "https://x")
    }
}
