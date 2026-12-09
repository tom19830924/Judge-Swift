import Foundation
import Foundry
import TelegramKit

/// 記住每個聊天室「目前唯一能選的那一則」：帶選項的問題（ask、/providers 這類），或是選單（/models）。
///
/// 通則是不讓用戶按到之前的東西：用戶打字、下別的指令，或是又送出新的選項時，之前那則的按鈕就收掉。
/// 按鈕的 payload 會變成一則普通訊息接在對話的最後面，所以按下舊問題的按鈕時，
/// 那句回答會脫離它原本的上下文（中間可能隔了幾十則訊息，甚至已經 /new 換了一段對話），
/// 代理人只會看到突然冒出來的一句話。寧可明確拒絕，也不要產生錯亂的對話。
actor LatestPrompt {
    enum Kind: Equatable {
        /// 帶選項的問題：按一次就有結果，按了就不再等待
        case choice
        /// 選單：會被按很多次（換頁、下一題），由開它的指令收尾
        case menu
    }

    struct Prompt: Equatable {
        var messageID: Int64
        /// 那則訊息現在的文字。收掉按鈕時要保留原文，而 Telegram 沒有依 ID 讀回訊息的方法。
        var text: String
        var kind = Kind.choice
    }

    /// 聊天室 → 目前能選的那一則
    private var prompts: [String: Prompt] = [:]

    func record(chatID: String, messageID: Int64, text: String, kind: Kind = .choice) {
        prompts[chatID] = Prompt(messageID: messageID, text: text, kind: kind)
    }

    /// 按下問題的按鈕：是還在等的那則才認領得到。認領後就不再等待，重複按不會再算數。
    func claim(chatID: String, messageID: Int64) -> Bool {
        guard let prompt = prompts[chatID], prompt.messageID == messageID, prompt.kind == .choice else {
            return false
        }
        prompts[chatID] = nil
        return true
    }

    /// 要收掉目前能選的那一則（用戶打字、下別的指令、送出新的選項）：交出來，交出去就不再等待
    func claim(chatID: String) -> Prompt? {
        prompts.removeValue(forKey: chatID)
    }

    func isLatest(chatID: String, messageID: Int64) -> Bool {
        prompts[chatID]?.messageID == messageID
    }

    /// 選單改寫了。還是目前那一則才回 true（已經被收掉的就不該再改寫、把按鈕加回去）；
    /// 改寫後沒有按鈕了就是選單結束，不再等待
    func updateMenu(chatID: String, messageID: Int64, text: String, finished: Bool) -> Bool {
        guard prompts[chatID]?.messageID == messageID else { return false }
        prompts[chatID] = finished ? nil : Prompt(messageID: messageID, text: text, kind: .menu)
        return true
    }
}

/// 把 Telegram SDK 接到 Judge 的 Channel 協定上。
/// 白名單過濾和長輪詢的重試策略屬於代理人這一側的決定，所以放在這裡而不是 SDK。
public struct TelegramChannel: Channel {
    /// 收訊息失敗後等多久再試
    public static let defaultRetryDelay = Duration.seconds(3)
    /// 按鈕被收掉時接在那則最後的一句。不管是用戶打字、下了別的指令、又送出新的選項，
    /// 還是按到已經失效的按鈕，一律這一句（用戶定的：不要好幾種說法）
    static let closedNote = "已處理"
    /// 真的按下選項時，接在問題那則最後的標記加上選的內容，一眼看出這是「已經選了的答案」
    static let chosenMark = "✅ "
    /// 控制按鈕的 callback_data 前綴，用來跟 ask 的選項分開。
    /// 選項的 callback_data 就是選項文字本身，模型不會寫出這種開頭。
    static let controlPrefix = "#control:"
    /// 選單按鈕的 callback_data 前綴（``MenuButton``）。按下去交給開選單的指令，不經過「只有最新一則問題有效」那套
    static let menuPrefix = "#menu:"

    let client: TelegramClient
    /// 只處理這些帳號的私訊。這是唯一的門，因為任何人都找得到這個 bot。
    let allowedUserIDs: Set<String>
    let retryDelay: Duration
    let logger: Logger
    /// 只有最新一則問題的按鈕能按。重啟後清空，舊按鈕一律失效——
    /// 重啟後代理人對當時的狀況也沒有記憶了。
    let latestPrompt = LatestPrompt()

    public init(
        client: TelegramClient,
        allowedUserIDs: Set<String>,
        retryDelay: Duration = defaultRetryDelay,
        logger: Logger = .standard,
    ) {
        self.client = client
        self.allowedUserIDs = allowedUserIDs
        self.retryDelay = retryDelay
        self.logger = logger
    }

    public func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws {
        var offset: Int64 = 0
        while true {
            try Task.checkCancellation()
            do {
                for update in try await client.getUpdates(offset: offset) {
                    offset = update.updateID + 1
                    if let query = update.callbackQuery {
                        await handle(query, onMessage: onMessage)
                        continue
                    }
                    guard let incoming = incoming(from: update) else { continue }
                    // 用戶打字或下指令時，把目前能選的那一則收掉，免得按鈕留在上面被誤按
                    await settlePendingPrompt(chatID: incoming.chatID)
                    await onMessage(incoming)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // 網路不穩、Telegram 暫時掛掉都不該讓代理人停掉，等一下再試
                logger.log("Telegram 收訊息失敗，重試中：\(error.readableMessage)")
                try await Task.sleep(for: retryDelay)
            }
        }
    }

    public func send(chatID: String, text: String, buttons: [ChoiceButton]) async throws {
        let markup = Self.markup(for: buttons)
        // 同一個聊天室同時只有一則能選，之前那則的按鈕先收掉
        if markup != nil { await settlePendingPrompt(chatID: chatID) }
        let sent = try await client.sendMessage(chatID: chatID, text: text, replyMarkup: markup)
        // 按鈕只掛在最後一則（長訊息會被拆開），所以記的也是那一則和它的文字
        if markup != nil, let last = sent.last {
            let lastPart = text.chunked(max: TelegramClient.maxMessageLength).last { !$0.isEmpty }
            await latestPrompt.record(chatID: chatID, messageID: last.messageID, text: lastPart ?? text)
        }
    }

    public func deleteMessage(chatID: String, messageID: String) async throws {
        guard let id = Int64(messageID) else { return }
        try await client.deleteMessage(chatID: chatID, messageID: id)
    }

    public func typing(chatID: String) async throws {
        try await client.sendChatAction(chatID: chatID)
    }

    /// 狀態訊息靜音送出：長任務期間會更新好幾次，每次都讓手機響很吵。
    /// 改寫失敗（網路問題、內容沒變）不影響任務本身，所以只記 log。
    ///
    /// 控制按鈕每次改寫都要重新帶上：`editMessageText` 沒帶 reply_markup 的話，
    /// 按鈕會跟著消失。收尾時給空的，送出空按鈕組才會把按鈕移掉。
    public func sendStatus(
        chatID: String, text: String, controls: [ControlAction]
    ) async throws -> StatusMessage {
        let sent = try await client.sendMessage(
            chatID: chatID, text: text, replyMarkup: Self.controlMarkup(for: controls),
            disableNotification: true)
        guard let messageID = sent.last?.messageID else { return .unsupported }
        let client = client
        let logger = logger
        return StatusMessage { updated, controls in
            do {
                try await client.editMessageText(
                    chatID: chatID, messageID: messageID, text: updated,
                    replyMarkup: Self.controlMarkup(for: controls) ?? .empty)
            } catch {
                logger.log(tag: chatID, "更新狀態訊息失敗：\(error.readableMessage)")
            }
        }
    }

    /// 選單訊息：一般送出，之後用 editMessageText 原地改寫文字和按鈕。
    /// 跟 ask 的選項不同，不登記成「等待中的問題」：選單會被按很多次，按了也不收掉按鈕
    public func sendMenu(chatID: String, text: String, rows: [[MenuButton]]) async throws -> MenuMessage {
        // 同一個聊天室同時只有一則能選，之前那則的按鈕先收掉
        await settlePendingPrompt(chatID: chatID)
        let sent = try await client.sendMessage(
            chatID: chatID, text: text, replyMarkup: Self.menuMarkup(rows))
        guard let messageID = sent.last?.messageID else {
            return MenuMessage(id: "") { _, _ in }
        }
        await latestPrompt.record(chatID: chatID, messageID: messageID, text: text, kind: .menu)
        let client = client
        let logger = logger
        let latestPrompt = latestPrompt
        return MenuMessage(id: String(messageID)) { updated, rows in
            // 已經被收掉的選單（用戶打字、下了別的指令）不再改寫，免得按鈕又冒出來
            let finished = Self.menuMarkup(rows) == nil
            guard
                await latestPrompt.updateMenu(
                    chatID: chatID, messageID: messageID, text: updated, finished: finished)
            else { return }
            do {
                try await client.editMessageText(
                    chatID: chatID, messageID: messageID, text: updated,
                    replyMarkup: Self.menuMarkup(rows) ?? .empty)
            } catch {
                logger.log(tag: chatID, "更新選單失敗：\(error.readableMessage)")
            }
        }
    }

    static func menuMarkup(_ rows: [[MenuButton]]) -> InlineKeyboardMarkup? {
        let usable = rows.map { row in
            row.map { InlineKeyboardButton(text: $0.label, callbackData: menuPrefix + $0.data) }
                .filter { $0.callbackData.utf8.count <= InlineKeyboardButton.maxCallbackDataBytes }
        }.filter { !$0.isEmpty }
        return usable.isEmpty ? nil : InlineKeyboardMarkup(rows: usable)
    }

    static func controlMarkup(for controls: [ControlAction]) -> InlineKeyboardMarkup? {
        guard !controls.isEmpty else { return nil }
        return InlineKeyboardMarkup(
            oneButtonPerRow: controls.map {
                InlineKeyboardButton(text: $0.label, callbackData: controlPrefix + $0.rawValue)
            })
    }

    /// Telegram 的 setMyCommands 是整份覆蓋，所以不用先刪：
    /// 送出目前支援的清單，上一版留下的指令就會跟著消失。
    public func setCommands(_ commands: [Command]) async throws {
        try await client.setMyCommands(
            commands.map { TelegramCommand(command: $0.name, description: $0.description) })
    }

    /// 按鈕的 payload 當成 callback_data：按下去就等於用戶打了那句話，不用在本地存任何狀態，
    /// 重啟後舊訊息上的按鈕照樣能用。payload 塞不進 64 bytes 的 callback_data 時直接略過。
    static func markup(for buttons: [ChoiceButton]) -> InlineKeyboardMarkup? {
        let usable =
            buttons
            .filter { $0.payload.utf8.count <= InlineKeyboardButton.maxCallbackDataBytes }
            .map { InlineKeyboardButton(text: $0.label, callbackData: $0.payload) }
        return usable.isEmpty ? nil : InlineKeyboardMarkup(oneButtonPerRow: usable)
    }

    /// 處理一次按鈕事件：先回報收到（手機上的按鈕才會停止轉圈），
    /// 再判斷這顆按鈕是不是還有效，有效才轉成訊息交給代理人。
    ///
    /// 控制按鈕不走「只有最新一則問題有效」那套：它不是在回答問題，
    /// 而且不會碰到等待中的問題。過期的（這一輪已經結束、或重啟前留下的）
    /// 照樣交出去，由代理人回答「現在沒有正在處理的工作」，用戶才知道按了沒作用。
    func handle(
        _ query: TelegramCallbackQuery, onMessage: @escaping @Sendable (IncomingMessage) async -> Void
    ) async {
        try? await client.answerCallbackQuery(id: query.id)
        guard var incoming = incoming(from: query), let message = query.message else { return }

        if incoming.text.hasPrefix(Self.controlPrefix) {
            guard
                let control = ControlAction(
                    rawValue: String(incoming.text.dropFirst(Self.controlPrefix.count)))
            else {
                logger.log(tag: incoming.chatID, "忽略不認識的控制按鈕：\(incoming.text)")
                return
            }
            incoming.text = ""
            incoming.control = control
            await onMessage(incoming)
            return
        }

        // 選單按鈕：只有目前那份選單有效，有效就交給開選單的指令
        if incoming.text.hasPrefix(Self.menuPrefix) {
            guard await latestPrompt.isLatest(chatID: incoming.chatID, messageID: message.messageID) else {
                logger.log(tag: incoming.chatID, "忽略過期的選單按鈕：\(incoming.text)")
                await settle(
                    chatID: incoming.chatID, messageID: message.messageID, original: message.text,
                    note: Self.closedNote)
                return
            }
            incoming.menu = MenuPress(
                messageID: String(message.messageID),
                data: String(incoming.text.dropFirst(Self.menuPrefix.count)))
            incoming.text = ""
            incoming.command = nil
            await onMessage(incoming)
            return
        }

        guard await latestPrompt.claim(chatID: incoming.chatID, messageID: message.messageID) else {
            // 過期的按鈕不產生訊息：那句回答已經接不回原本的上下文了
            logger.log(tag: incoming.chatID, "忽略過期按鈕：\(incoming.text)")
            await settle(
                chatID: incoming.chatID, messageID: message.messageID, original: message.text,
                note: Self.closedNote)
            return
        }
        await settle(
            chatID: incoming.chatID, messageID: message.messageID, original: message.text,
            note: Self.chosenMark + (query.data ?? ""))
        await onMessage(incoming)
    }

    /// 收掉目前能選的那一則：用戶打字、下別的指令，或是又送出新的選項時。
    /// 按鈕留在上面只會被誤按，而且那句答案會接到完全不同的上下文去。
    /// 「同一個聊天室同時只有一則能選」這條通則只在這裡做，其他地方不要自己收按鈕。
    func settlePendingPrompt(chatID: String) async {
        guard let prompt = await latestPrompt.claim(chatID: chatID) else { return }
        await settle(
            chatID: chatID, messageID: prompt.messageID, original: prompt.text, note: Self.closedNote)
    }

    /// 問題有了結果就把結果接在那則最後並移除按鈕，避免重複按。失敗不影響訊息本身的處理。
    ///
    /// 原文要留著：問題那則同時也是模型的分析，蓋掉就看不到當初為什麼這樣問。
    /// 拿不到原文時（例如 Telegram 沒附上）只好整則改寫成結果。
    func settle(chatID: String, messageID: Int64, original: String?, note: String) async {
        try? await client.editMessageText(
            chatID: chatID, messageID: messageID, text: Self.settled(original, note: note))
    }

    static func settled(_ original: String?, note: String) -> String {
        guard let original, !original.isEmpty else { return note }
        return original + "\n\n" + note
    }

    /// 把一筆 update 轉成內部訊息；不該處理的（非私訊、不在白名單、沒有文字）回 nil
    func incoming(from update: TelegramUpdate) -> IncomingMessage? {
        guard let message = update.message, let text = message.text, let from = message.from else {
            return nil
        }
        let command = message.command.map {
            CommandInvocation(name: String($0.name.dropFirst()), argument: $0.argument)
        }
        var incoming = incoming(text: text, from: from, chat: message.chat, command: command)
        incoming?.messageID = String(message.messageID)
        return incoming
    }

    /// 按下按鈕等同用戶把按鈕上的字打出來傳送，所以轉成一般的訊息，Agent 不用認識按鈕
    ///
    /// 按鈕的 payload 沒有 entity 可以依靠（那是 Telegram 替**用戶輸入**標的），
    /// 所以指令要自己認。這裡可以自己認是因為 payload 是程式自己組出來的
    /// （例如 `/resume 2`），不是用戶打的，格式已知。
    func incoming(from query: TelegramCallbackQuery) -> IncomingMessage? {
        guard let data = query.data, let chat = query.message?.chat else { return nil }
        return incoming(
            text: data, from: query.from, chat: chat, command: Self.command(inPayload: data))
    }

    /// 從按鈕 payload 切出指令：`/名稱` 加上後面剩下的文字
    static func command(inPayload payload: String) -> CommandInvocation? {
        guard payload.hasPrefix("/") else { return nil }
        let body = payload.dropFirst()
        let parts = body.split(separator: " ", maxSplits: 1)
        guard let name = parts.first, !name.isEmpty else { return nil }
        let argument = parts.count > 1 ? String(parts[1]) : ""
        return CommandInvocation(
            name: String(name), argument: argument.trimmingCharacters(in: .whitespaces))
    }

    /// 白名單和私訊的檢查，訊息和按鈕事件共用
    func incoming(
        text: String, from: TelegramUser, chat: TelegramChat, command: CommandInvocation?,
    ) -> IncomingMessage? {
        let userID = String(from.id)
        guard chat.type == "private", allowedUserIDs.contains(userID) else {
            logger.log("忽略：帳號 \(userID)，聊天類型 \(chat.type)")
            return nil
        }
        return IncomingMessage(chatID: String(chat.id), userID: userID, text: text, command: command)
    }
}

/// Telegram 通訊軟體的定義：需要哪些設定、怎麼建立。
public enum TelegramChannelProvider {
    public static let definition = ChannelDefinition(
        id: "telegram",
        displayName: "Telegram",
        fields: [
            SettingField(
                key: "TELEGRAM_BOT_TOKEN", label: "Bot token", secret: true,
                hint: "在 Telegram 找 @BotFather 建立 bot 取得"),
            SettingField(
                key: "allowedUserIds", label: "允許的 TG user ID（多個用逗號分隔）",
                hint: "傳訊息給 @userinfobot 可以查到自己的 ID。只有這些帳號的私訊會被處理"),
        ],
        create: { settings, logger in
            let options = try settings.decode(TelegramSettings.self, owner: "Telegram")
            guard !options.allowedUserIds.isEmpty else {
                throw MissingSettings(owner: "Telegram", labels: ["至少一個允許的 user ID"])
            }
            return TelegramChannel(
                client: TelegramClient(token: try settings.require("TELEGRAM_BOT_TOKEN")),
                allowedUserIDs: options.allowedUserIds,
                logger: logger,
            )
        },
    )
}

/// Telegram 在 config.json 的 settings。bot token 不在這裡，從 .env 拿。
struct TelegramSettings: Decodable {
    /// 寫成陣列 `[1, 2]`、單一數字或逗號分隔的字串 `"1,2"` 都可以
    var allowedUserIds: Set<String>

    enum CodingKeys: String, CodingKey {
        case allowedUserIds
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let ids: [String]
        if let text = try? container.decode(String.self, forKey: .allowedUserIds) {
            ids = text.split(separator: ",").map(String.init)
        } else if let number = try? container.decode(Int.self, forKey: .allowedUserIds) {
            ids = [String(number)]
        } else if let numbers = try? container.decode([Int].self, forKey: .allowedUserIds) {
            ids = numbers.map(String.init)
        } else {
            ids = try container.decode([String].self, forKey: .allowedUserIds)
        }
        allowedUserIds = Set(
            ids.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }
}
