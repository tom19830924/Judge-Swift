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

    @Test("按鈕一列一顆，轉成 Telegram 要的形狀")
    func encodesOneButtonPerRow() {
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
