import Foundation
import Foundry
import Testing

@testable import TelegramKit

@Suite("Telegram 資料型別")
struct TelegramTypesTests {
    func decode<Value: Decodable>(_ json: String, as type: Value.Type = Value.self) throws -> Value {
        try JSONDecoder().decode(Value.self, from: Data(json.utf8))
    }

    @Test("解得出按鈕事件：誰按的、按到什麼、按鈕在哪則訊息上")
    func decodesCallbackQuery() throws {
        let update: TelegramUpdate = try decode(
            """
            {"update_id":9,"callback_query":{"id":"cb-1","from":{"id":42},"data":"是",
            "message":{"message_id":7,"text":"要開始嗎？","chat":{"id":100,"type":"private"}}}}
            """)
        #expect(update.updateID == 9)
        #expect(update.message == nil)
        let query = try #require(update.callbackQuery)
        #expect(query.id == "cb-1")
        #expect(query.from.id == 42)
        #expect(query.data == "是")
        #expect(query.message?.messageID == 7)
        #expect(query.message?.chat.id == 100)
    }

    @Test("一般訊息的 update 沒有按鈕事件")
    func decodesPlainUpdate() throws {
        let update: TelegramUpdate = try decode(
            """
            {"update_id":5,"message":{"message_id":1,"text":"一","from":{"id":42},
            "chat":{"id":100,"type":"private"}}}
            """)
        #expect(update.callbackQuery == nil)
        #expect(update.message?.text == "一")
    }

    @Test("照 entity 標的範圍切出指令名和參數")
    func readsCommandFromEntity() throws {
        // 這段 JSON 是真的收到過的 update，照抄下來
        let update: TelegramUpdate = try decode(
            """
            {"update_id":210457622,"message":{"message_id":2245,"from":{"id":793765384},
            "chat":{"id":793765384,"type":"private"},"date":1796625876,
            "text":"/rename Judge 代理人開發進度",
            "entities":[{"offset":0,"length":7,"type":"bot_command"}]}}
            """)
        let command = try #require(update.message?.command)
        #expect(command.name == "/rename")
        #expect(command.argument == "Judge 代理人開發進度")
    }

    @Test("沒有參數時只有指令名")
    func readsBareCommand() {
        let message = TelegramMessage(
            messageID: 1, text: "/status", chat: TelegramChat(id: 1, type: "private"),
            entities: [TelegramMessageEntity(type: "bot_command", offset: 0, length: 7)])
        #expect(message.command?.name == "/status")
        #expect(message.command?.argument == "")
    }

    @Test("沒有 entity 或不是指令時不算指令")
    func withoutCommandEntity() {
        let chat = TelegramChat(id: 1, type: "private")
        #expect(TelegramMessage(messageID: 1, text: "/new", chat: chat).command == nil)
        #expect(
            TelegramMessage(
                messageID: 1, text: "看 https://x", chat: chat,
                entities: [TelegramMessageEntity(type: "url", offset: 2, length: 9)]
            ).command == nil)
    }

    @Test("指令不在開頭就不算指令")
    func ignoresCommandNotAtStart() {
        let message = TelegramMessage(
            messageID: 1, text: "看看 /tmp", chat: TelegramChat(id: 1, type: "private"),
            entities: [TelegramMessageEntity(type: "bot_command", offset: 3, length: 4)])
        #expect(message.command == nil)
    }

    @Test("長度對不上文字時不當成指令，不會切爆")
    func ignoresOutOfRangeEntity() {
        let chat = TelegramChat(id: 1, type: "private")
        #expect(
            TelegramMessage(
                messageID: 1, text: "/new", chat: chat,
                entities: [TelegramMessageEntity(type: "bot_command", offset: 0, length: 99)]
            ).command == nil)
        #expect(
            TelegramMessage(
                messageID: 1, text: "/new", chat: chat,
                entities: [TelegramMessageEntity(type: "bot_command", offset: 0, length: 0)]
            ).command == nil)
    }

    @Test("emoji 在參數裡也切得對：offset 的單位是 UTF-16 碼元")
    func handlesSurrogatePairsInArgument() {
        // 🎉 佔兩個碼元，用字元數去切的話參數會少一個字
        let message = TelegramMessage(
            messageID: 1, text: "/rename 🎉 慶功", chat: TelegramChat(id: 1, type: "private"),
            entities: [TelegramMessageEntity(type: "bot_command", offset: 0, length: 7)])
        #expect(message.command?.argument == "🎉 慶功")
    }

    @Test("按鈕一列一顆，轉成 Telegram 要的形狀") func encodesOneButtonPerRow() {
        let markup = InlineKeyboardMarkup(oneButtonPerRow: [
            InlineKeyboardButton(text: "是", callbackData: "是"),
            InlineKeyboardButton(text: "否", callbackData: "否"),
        ])
        #expect(
            markup.json == [
                "inline_keyboard": [
                    [["text": "是", "callback_data": "是"]],
                    [["text": "否", "callback_data": "否"]],
                ]
            ])
    }

    @Test("空的按鈕組代表移除按鈕")
    func encodesEmptyMarkup() {
        #expect(InlineKeyboardMarkup.empty.json == ["inline_keyboard": .array([])])
    }
}
