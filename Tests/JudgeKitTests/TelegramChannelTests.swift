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
        userID: Int64 = 42, chatType: String = "private", text: String? = "你好", updateID: Int64 = 1,
        entities: [TelegramMessageEntity]? = nil,
    )
        -> TelegramUpdate
    {
        TelegramUpdate(
            updateID: updateID,
            message: TelegramMessage(
                messageID: 7, text: text, from: TelegramUser(id: userID),
                chat: TelegramChat(id: 100, type: chatType), entities: entities),
        )
    }

    /// Telegram 替指令標的 entity：長度是 UTF-16 碼元數，指令名都是 ASCII 所以等於字元數
    func commandEntity(length: Int, offset: Int = 0) -> TelegramMessageEntity {
        TelegramMessageEntity(type: "bot_command", offset: offset, length: length)
    }

    func callback(
        userID: Int64 = 42, data: String? = "是", chatType: String = "private",
    ) -> TelegramCallbackQuery {
        TelegramCallbackQuery(
            id: "cb-1", from: TelegramUser(id: userID),
            message: TelegramMessage(
                messageID: 7, text: "要開始嗎？", chat: TelegramChat(id: 100, type: chatType)),
            data: data,
        )
    }

    @Test("白名單內的私訊會被轉成內部訊息")
    func acceptsAllowedPrivateMessage() {
        #expect(
            converter().incoming(from: update())
                == IncomingMessage(chatID: "100", userID: "42", text: "你好", messageID: "7"))
    }

    @Test("Telegram 標成指令的訊息會帶著指令送進來")
    func carriesCommand() {
        let message = update(text: "/rename Judge 開發進度", entities: [commandEntity(length: 7)])
        let incoming = converter().incoming(from: message)
        #expect(incoming?.command == CommandInvocation(name: "rename", argument: "Judge 開發進度"))
        // text 保留原樣：指令只是多一個解讀，不是取代
        #expect(incoming?.text == "/rename Judge 開發進度")
    }

    @Test("沒有 entity 就是一般訊息，交給模型")
    func withoutEntityIsPlainText() {
        // Telegram 不把 /你好 當指令（名稱只能是英數和底線），我們也不該自己認
        #expect(converter().incoming(from: update(text: "/你好"))?.command == nil)
    }

    @Test("句子中間的指令不算，只認開頭那一個")
    func ignoresCommandInMiddle() {
        let message = update(
            text: "看看 /tmp 裡面有什麼", entities: [commandEntity(length: 4, offset: 3)])
        #expect(converter().incoming(from: message)?.command == nil)
    }

    @Test("指令名大小寫原樣保留，打錯就是打錯")
    func keepsCommandCase() {
        let message = update(text: "/New", entities: [commandEntity(length: 4)])
        #expect(converter().incoming(from: message)?.command == CommandInvocation(name: "New"))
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
        #expect(try await transport.requestBody(0)["reply_markup"] == nil)
    }

    @Test("帶按鈕送出時，按鈕文字同時當成按下去回傳的資料")
    func sendsButtons() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":1}}"#)
        try await makeChannel(transport)
            .send(chatID: "100", text: "要開始嗎？", buttons: [ChoiceButton("是"), ChoiceButton("否")])
        let keyboard = try await transport.requestBody(0)["reply_markup"]?["inline_keyboard"]
        #expect(
            keyboard
                == .array([
                    .array([["text": "是", "callback_data": "是"]]),
                    .array([["text": "否", "callback_data": "否"]]),
                ]))
    }

    @Test("按鈕顯示的文字和按下去送出的內容可以不一樣")
    func sendsDistinctLabelAndPayload() throws {
        let long = String(repeating: "字", count: 30)
        let markup = try #require(
            TelegramChannel.markup(for: [ChoiceButton(label: long, payload: "/resume 1")]))
        #expect(markup.rows[0][0].text == long)
        #expect(markup.rows[0][0].callbackData == "/resume 1")
    }

    @Test("送出的內容超過 64 bytes 塞不進回傳資料，略過那一顆")
    func dropsOverlongButtons() throws {
        let long = String(repeating: "字", count: 30)
        let markup = try #require(TelegramChannel.markup(for: [ChoiceButton("好"), ChoiceButton(long)]))
        #expect(markup.rows.count == 1)
        #expect(markup.rows[0][0].text == "好")
    }

    @Test("沒有可用的按鈕時不送 reply_markup")
    func omitsEmptyMarkup() {
        #expect(TelegramChannel.markup(for: []) == nil)
    }

    @Test("按下按鈕等同用戶打出那段文字")
    func convertsCallbackQuery() {
        #expect(
            converter().incoming(from: callback())
                == IncomingMessage(chatID: "100", userID: "42", text: "是"))
    }

    @Test("按鈕送出的指令沒有 entity 可以靠，自己從 payload 認")
    func parsesCommandInCallbackPayload() {
        // /resume 清單的按鈕 payload 是程式自己組的，格式已知
        let incoming = converter().incoming(from: callback(data: "/resume 2"))
        #expect(incoming?.command == CommandInvocation(name: "resume", argument: "2"))
        #expect(converter().incoming(from: callback(data: "繼續"))?.command == nil)
    }

    @Test("白名單外的帳號按按鈕也被擋掉")
    func rejectsCallbackFromUnknownUser() {
        #expect(converter().incoming(from: callback(userID: 99)) == nil)
    }

    @Test("按鈕事件缺資料時忽略")
    func ignoresCallbackWithoutData() {
        #expect(converter().incoming(from: callback(data: nil)) == nil)
    }

    @Test("按下最新的問題會回報收到，在那則最後接上選中的選項、移除按鈕")
    func settlesCallbackQuery() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":7}}"#)
        let channel = makeChannel(transport)
        // 先送出帶按鈕的問題，這一則才是「最新的問題」
        try await channel.send(chatID: "100", text: "要開始嗎？", buttons: [ChoiceButton("是")])
        await channel.handle(callback()) { _ in }

        #expect(await transport.requests[1].url.path == "/botT/answerCallbackQuery")
        #expect(await transport.requests[2].url.path == "/botT/editMessageText")
        let body = try await transport.requestBody(2)
        #expect(body["text"]?.stringValue == "要開始嗎？\n\n\(TelegramChannel.chosenMark)是")
        #expect(body["reply_markup"]?["inline_keyboard"] == .array([]))
    }

    @Test("按下舊問題的按鈕只留下說明，不會變成訊息")
    func ignoresExpiredButton() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":99}}"#)
        let channel = makeChannel(transport)
        // 最新的問題是 99，按的卻是 7：中間已經問過別的問題了
        try await channel.send(chatID: "100", text: "新的問題？", buttons: [ChoiceButton("好")])
        let received = Received()
        await channel.handle(callback()) { await received.add($0.text) }

        #expect(await received.texts.isEmpty)
        let body = try await transport.requestBody(2)
        #expect(body["text"]?.stringValue == "要開始嗎？\n\n\(TelegramChannel.closedNote)")
    }

    @Test("按下狀態訊息上的停止按鈕，轉成控制事件交出去，不碰等待中的問題")
    func forwardsControlButton() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":7}}"#)
        let channel = makeChannel(transport)
        let received = Received()
        let query = TelegramCallbackQuery(
            id: "cb-1", from: TelegramUser(id: 42),
            message: TelegramMessage(
                messageID: 9, text: "⏳ 步驟 3", chat: TelegramChat(id: 100, type: "private")),
            data: TelegramChannel.controlPrefix + "stop")
        let controls = ControlBox()
        await channel.handle(query) {
            await received.add($0.text)
            await controls.set($0.control)
        }

        #expect(await controls.value == .stop)
        #expect(await received.texts == [""], "控制按鈕不該被當成用戶打的字")
        // 只回報收到，不改寫訊息：狀態訊息由代理人自己收尾
        #expect(await transport.requests.map(\.url.path) == ["/botT/answerCallbackQuery"])
    }

    @Test("狀態訊息帶著控制按鈕送出，改寫時重新帶上，收尾時移除")
    func statusMessageCarriesControls() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":7}}"#)
        let status = try await makeChannel(transport).sendStatus(
            chatID: "100", text: "⏳ 開始", controls: [.stop])
        await status.update("⏳ 步驟 2", [.stop])
        await status.update("✅ 完成", [])

        let sent = try await transport.requestBody(0)
        let button = sent["reply_markup"]?["inline_keyboard"]?.arrayValue?.first?.arrayValue?.first
        #expect(button?["text"]?.stringValue == ControlAction.stop.label)
        #expect(button?["callback_data"]?.stringValue == TelegramChannel.controlPrefix + "stop")
        // editMessageText 沒帶 reply_markup 會把按鈕拿掉，所以改寫時要重新帶
        #expect(
            try await transport.requestBody(1)["reply_markup"]?["inline_keyboard"]?.arrayValue?.count == 1)
        #expect(try await transport.requestBody(2)["reply_markup"]?["inline_keyboard"] == .array([]))
    }

    @Test("選單訊息帶著選單前綴送出，改寫時換上新的按鈕，給空的就收掉")
    func sendsMenu() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":7}}"#)
        let menu = try await makeChannel(transport).sendMenu(
            chatID: "100", text: "選模型", rows: [[MenuButton(label: "gpt", data: "models:c0")]])
        #expect(menu.id == "7")
        await menu.update("已換成 gpt", [])

        let sent = try await transport.requestBody(0)
        let button = sent["reply_markup"]?["inline_keyboard"]?.arrayValue?.first?.arrayValue?.first
        #expect(button?["callback_data"]?.stringValue == TelegramChannel.menuPrefix + "models:c0")
        #expect(await transport.requests[1].url.path == "/botT/editMessageText")
        #expect(try await transport.requestBody(1)["reply_markup"]?["inline_keyboard"] == .array([]))
    }

    @Test("按下目前那份選單的按鈕，轉成選單事件交出去：不當成打字，也不收掉按鈕")
    func forwardsMenuButton() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":7}}"#)
        let channel = makeChannel(transport)
        _ = try await channel.sendMenu(
            chatID: "100", text: "選模型", rows: [[MenuButton(label: "a", data: "models:c0")]])
        let box = MenuBox()
        await channel.handle(callback(data: TelegramChannel.menuPrefix + "models:p1")) { await box.set($0) }

        let incoming = try #require(await box.value)
        #expect(incoming.menu == MenuPress(messageID: "7", data: "models:p1"))
        #expect(incoming.text.isEmpty && incoming.command == nil)
        // 只回報收到，選單由開它的指令自己改寫
        #expect(
            await transport.requests.map(\.url.path) == ["/botT/sendMessage", "/botT/answerCallbackQuery"])
        #expect(await channel.latestPrompt.isLatest(chatID: "100", messageID: 7))
    }

    @Test("選單開著時用戶打字或下指令：選單收掉按鈕、接上已取消，之後指令再改寫也不會把按鈕加回去")
    func typingCancelsMenu() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":7}}"#)
        let channel = makeChannel(transport)
        let menu = try await channel.sendMenu(
            chatID: "100", text: "選模型", rows: [[MenuButton(label: "a", data: "models:c0")]])
        await channel.settlePendingPrompt(chatID: "100")
        let cancel = try await transport.requestBody(1)
        #expect(cancel["text"]?.stringValue == "選模型\n\n" + TelegramChannel.closedNote)
        #expect(cancel["reply_markup"]?["inline_keyboard"] == .array([]))

        await menu.update("選模型（第 2 頁）", [[MenuButton(label: "b", data: "models:c1")]])
        #expect(await transport.requests.count == 2, "已經收掉的選單不該再被改寫")
    }

    @Test("又送出新的選項時，之前那則（選單或問題）收掉按鈕；按舊選單的按鈕只留下說明")
    func newOptionsReplaceOld() async throws {
        let transport = FakeTransport(
            replies: [
                .json(#"{"ok":true,"result":{"message_id":7}}"#),
                .json(#"{"ok":true,"result":true}"#),
                .json(#"{"ok":true,"result":{"message_id":8}}"#),
            ], fallback: .json(#"{"ok":true,"result":true}"#))
        let channel = makeChannel(transport)
        _ = try await channel.sendMenu(
            chatID: "100", text: "選模型", rows: [[MenuButton(label: "a", data: "models:c0")]])
        try await channel.send(chatID: "100", text: "選服務商", buttons: [ChoiceButton("mixroute")])
        let replaced = try await transport.requestBody(1)
        #expect(replaced["text"]?.stringValue == "選模型\n\n" + TelegramChannel.closedNote)
        #expect(await channel.latestPrompt.isLatest(chatID: "100", messageID: 8))

        let box = MenuBox()
        await channel.handle(callback(data: TelegramChannel.menuPrefix + "models:c0")) { await box.set($0) }
        #expect(await box.value == nil, "舊選單的按鈕不該交出去")
    }

    @Test("沒送過任何按鈕時，按鈕事件一律當成過期")
    func treatsUnknownButtonAsExpired() async throws {
        // 重啟後記憶清空就是這個情況：代理人對當時的狀況也沒有記憶了
        let transport = FakeTransport(json: #"{"ok":true,"result":true}"#)
        let received = Received()
        await makeChannel(transport).handle(callback()) { await received.add($0.text) }
        #expect(await received.texts.isEmpty)
        let expired = try await transport.requestBody(1)["text"]?.stringValue
        #expect(expired == "要開始嗎？\n\n\(TelegramChannel.closedNote)")
    }

    @Test("送出新的按鈕會讓同一個聊天室的舊按鈕失效")
    func newButtonsExpireOldOnes() async throws {
        let prompt = LatestPrompt()
        await prompt.record(chatID: "100", messageID: 7, text: "舊")
        #expect(await prompt.isLatest(chatID: "100", messageID: 7))
        await prompt.record(chatID: "100", messageID: 8, text: "新")
        #expect(await prompt.isLatest(chatID: "100", messageID: 7) == false)
        #expect(await prompt.isLatest(chatID: "100", messageID: 8))
    }

    @Test("認領過的問題不會再被認領第二次")
    func claimsPromptOnce() async throws {
        let prompt = LatestPrompt()
        await prompt.record(chatID: "100", messageID: 7, text: "問")
        #expect(await prompt.claim(chatID: "100", messageID: 7))
        #expect(await prompt.claim(chatID: "100", messageID: 7) == false)
        #expect(await prompt.claim(chatID: "100") == nil)
    }

    @Test("各聊天室的最新問題分開記")
    func tracksPromptsPerChat() async throws {
        let prompt = LatestPrompt()
        await prompt.record(chatID: "100", messageID: 7, text: "問")
        await prompt.record(chatID: "200", messageID: 9, text: "問")
        #expect(await prompt.isLatest(chatID: "100", messageID: 7))
        #expect(await prompt.isLatest(chatID: "200", messageID: 9))
        #expect(await prompt.isLatest(chatID: "200", messageID: 7) == false)
    }

    @Test("不帶按鈕的訊息不會影響最新問題的紀錄")
    func plainMessagesDoNotRecordPrompt() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":7}}"#)
        let channel = makeChannel(transport)
        try await channel.send(chatID: "100", text: "要開始嗎？", buttons: [ChoiceButton("是")])
        // 問完之後又講了幾句話，按鈕仍然有效
        try await channel.send(chatID: "100", text: "補充說明")
        #expect(await channel.latestPrompt.isLatest(chatID: "100", messageID: 7))
    }

    @Test("用戶改用打字回答時，問題那則保留原文、接上已直接回覆並收掉按鈕")
    func settlesPromptWhenUserTypes() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":7}}"#)
        let channel = makeChannel(transport)
        try await channel.send(chatID: "100", text: "要開始嗎？", buttons: [ChoiceButton("是")])
        await channel.settlePendingPrompt(chatID: "100")

        let body = try await transport.requestBody(1)
        #expect(await transport.requests[1].url.path == "/botT/editMessageText")
        #expect(body["text"]?.stringValue == "要開始嗎？\n\n\(TelegramChannel.closedNote)")
        // 按鈕移掉了，之後滑回去也按不到
        #expect(body["reply_markup"]?["inline_keyboard"] == .array([]))
        #expect(await channel.latestPrompt.isLatest(chatID: "100", messageID: 7) == false)
    }

    @Test("沒有等待中的問題時，打字不會多送任何請求")
    func typingWithoutPromptDoesNothing() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":true}"#)
        await makeChannel(transport).settlePendingPrompt(chatID: "100")
        #expect(await transport.requestCount == 0)
    }

    @Test("長問題被拆成多則時，記下的原文是掛按鈕的最後一則")
    func recordsLastPartOfLongPrompt() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":{"message_id":7}}"#)
        let channel = makeChannel(transport)
        let tail = "最後的問句？"
        let text = String(repeating: "分", count: TelegramClient.maxMessageLength) + tail
        try await channel.send(chatID: "100", text: text, buttons: [ChoiceButton("是")])
        await channel.settlePendingPrompt(chatID: "100")

        let body = try await transport.requestBody(2)
        #expect(body["text"]?.stringValue == "\(tail)\n\n\(TelegramChannel.closedNote)")
    }

    @Test("拿不到原文時，問題那則整則改寫成結果")
    func settlesWithoutOriginal() {
        #expect(TelegramChannel.settled(nil, note: "✅ 是") == "✅ 是")
        #expect(TelegramChannel.settled("", note: "✅ 是") == "✅ 是")
        #expect(TelegramChannel.settled("問？", note: "✅ 是") == "問？\n\n✅ 是")
    }

    @Test("收到一般訊息時會順手收掉等待中的問題")
    func pollingSettlesPromptOnText() async throws {
        let transport = FakeTransport(
            replies: [
                .json(#"{"ok":true,"result":{"message_id":7}}"#),
                .json(
                    """
                    {"ok":true,"result":[{"update_id":5,"message":{"message_id":8,"text":"我有別的想法",
                    "from":{"id":42},"chat":{"id":100,"type":"private"}}}]}
                    """),
            ],
            fallback: .json(#"{"ok":true,"result":[]}"#))
        let channel = makeChannel(transport)
        try await channel.send(chatID: "100", text: "要開始嗎？", buttons: [ChoiceButton("是")])
        let received = Received()
        let task = Task { try await channel.start { await received.add($0.text) } }
        try await waitUntil { await received.texts == ["我有別的想法"] }
        task.cancel()
        _ = try? await task.value

        // 打字回答照樣交給代理人，同時問題那則被收掉
        #expect(await channel.latestPrompt.isLatest(chatID: "100", messageID: 7) == false)
        let edits = await transport.requests.filter { $0.url.path == "/botT/editMessageText" }
        #expect(edits.count == 1)
    }

    @Test("長輪詢把按鈕事件也交給 handler")
    func pollsCallbackQuery() async throws {
        let transport = FakeTransport(
            replies: [
                .json(#"{"ok":true,"result":{"message_id":7}}"#),
                .json(
                    """
                    {"ok":true,"result":[{"update_id":5,"callback_query":{"id":"cb-1",
                    "from":{"id":42},"data":"是","message":{"message_id":7,"text":"要開始嗎？",
                    "chat":{"id":100,"type":"private"}}}}]}
                    """),
            ],
            fallback: .json(#"{"ok":true,"result":[]}"#))
        let channel = makeChannel(transport)
        // 按鈕要先送出去才有效，否則會被當成重啟前的舊按鈕
        try await channel.send(chatID: "100", text: "要開始嗎？", buttons: [ChoiceButton("是")])
        let received = Received()
        let task = Task { try await channel.start { await received.add($0.text) } }
        try await waitUntil { await received.texts == ["是"] }
        task.cancel()
        _ = try? await task.value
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
    @Test("註冊指令選單會送出不帶斜線的名稱和說明")
    func registersCommandMenu() async throws {
        let transport = FakeTransport(json: #"{"ok":true,"result":true}"#)
        try await makeChannel(transport).setCommands([
            Command(name: "new", description: "開新的對話"),
            Command(name: "status", description: "看目前的模型和對話"),
        ])

        let body = try await transport.requestBody(0)
        #expect(body["commands"]?.arrayValue?.count == 2)
        // Telegram 的 command 欄位不帶斜線，帶了會被拒絕
        #expect(body["commands"]?.arrayValue?.first?["command"] == "new")
        #expect(body["commands"]?.arrayValue?.first?["description"] == "開新的對話")
        #expect(await transport.requests.first?.url.absoluteString.hasSuffix("setMyCommands") == true)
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

    @Test("白名單寫成逗號字串、單一數字、陣列都認")
    func readsAllowListForms() throws {
        let forms: [JSONValue] = ["42, 43", [42, 43], ["42", "43"]]
        for form in forms {
            let options = try (["allowedUserIds": form] as Settings)
                .decode(TelegramSettings.self, owner: "Telegram")
            #expect(options.allowedUserIds == ["42", "43"])
        }
        let single = try (["allowedUserIds": 42] as Settings)
            .decode(TelegramSettings.self, owner: "Telegram")
        #expect(single.allowedUserIds == ["42"])
    }

    @Test("白名單型別不對時講出欄位名稱")
    func rejectsWrongAllowListType() {
        do {
            _ = try (["allowedUserIds": true] as Settings)
                .decode(TelegramSettings.self, owner: "Telegram")
            Issue.record("應該要丟錯")
        } catch let error as InvalidSetting {
            #expect(error.key == "allowedUserIds")
        } catch {
            Issue.record("錯誤型別不對：\(error)")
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

/// 記下交出去的那則訊息
actor MenuBox {
    var value: IncomingMessage?
    func set(_ value: IncomingMessage) { self.value = value }
}

/// 記下交出去的控制事件
actor ControlBox {
    var value: ControlAction?
    func set(_ value: ControlAction?) { self.value = value }
}
