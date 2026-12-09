import Foundation
import Foundry
import HTTPKit
import TelegramKit

/// 設定模式用到的 Telegram 操作。正式用 `TelegramClient`，測試換成假的
protocol SetupMessenger: Sendable {
    /// 送出一則訊息，回傳它的編號（之後要原地更新、或判斷按的是不是這則的按鈕）
    func send(chatID: String, text: String, markup: InlineKeyboardMarkup?) async throws -> Int64
    /// 改寫訊息的文字和按鈕
    func edit(chatID: String, messageID: Int64, text: String, markup: InlineKeyboardMarkup) async throws
    func delete(chatID: String, messageID: Int64) async throws
    /// 回報收到按鈕點擊，手機上的按鈕才會停止轉圈
    func answer(callbackID: String) async throws
}

extension TelegramClient: SetupMessenger {
    func send(chatID: String, text: String, markup: InlineKeyboardMarkup?) async throws -> Int64 {
        try await sendMessage(chatID: chatID, text: text, replyMarkup: markup).last?.messageID ?? 0
    }

    func edit(chatID: String, messageID: Int64, text: String, markup: InlineKeyboardMarkup) async throws {
        try await editMessageText(chatID: chatID, messageID: messageID, text: text, replyMarkup: markup)
    }

    func delete(chatID: String, messageID: Int64) async throws {
        try await deleteMessage(chatID: chatID, messageID: messageID)
    }

    func answer(callbackID: String) async throws {
        try await answerCallbackQuery(id: callbackID)
    }
}

extension AgentSetup {
    /// 還沒開始設定時，收到訊息的回覆
    static let notReadyReply = "這個代理人還沒設定模型。打 /init 開始設定。"

    /// 讓機器人上線，在 Telegram 上用 `/init` 設定模型。設定完成就回傳，由 `Runtime.run` 接著用正常模式啟動。
    ///
    /// 不經過一般對話用的 `TelegramChannel`：設定時要勾選清單、刪掉貼了 key 的訊息，
    /// 交接前也要先跟 Telegram 確認訊息都處理完了，這些都要自己控制。
    /// - Throws: ``RuntimeError`` 如果設定檔讀不到、缺 token 或主人的帳號，或同一個代理人已經在跑
    static func serve(paths: AgentPaths, logger: Logger) async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: paths.config))
        let config = try JSONDecoder().decode(Config.self, from: data)
        guard let token = DotEnv.load(from: paths.env)["TELEGRAM_BOT_TOKEN"], !token.isEmpty else {
            throw RuntimeError.message("\(paths.env) 少了 TELEGRAM_BOT_TOKEN")
        }
        let owners = Set(
            (config.channel.settings["allowedUserIds"]?.stringValue ?? "")
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        guard !owners.isEmpty else {
            throw RuntimeError.message("\(paths.config) 少了允許的 Telegram 帳號（allowedUserIds）")
        }

        let lock = try PIDLock.acquire(path: paths.pid)
        defer { lock.release() }
        // 設定模式沒有指令可跑，傳一個空的進去，Ctrl+C 時照樣會放掉鎖
        let interrupts = Runtime.installInterruptHandlers(
            commands: ShellProcessRegistry(), lock: lock, logger: logger)
        defer { for source in interrupts { source.cancel() } }

        let client = TelegramClient(token: token)
        logger.log("Judge 已啟動（設定模式）：\(paths.name)，還沒設定模型，在 Telegram 打 /init 設定")
        do {
            try await client.setMyCommands([TelegramCommand(command: "init", description: "設定模型")])
        } catch {
            logger.log("指令選單註冊失敗：\(error.readableMessage)")
        }

        var flow = InitFlow(fetchModels: listModels)
        var offset: Int64 = 0
        while true {
            let updates: [TelegramUpdate]
            do {
                updates = try await client.getUpdates(offset: offset)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                logger.log("Telegram 收訊息失敗，重試中：\(error.readableMessage)")
                try await Task.sleep(for: .seconds(3))
                continue
            }
            for update in updates {
                offset = update.updateID + 1
                guard let result = await flow.handle(update, owners: owners, messenger: client) else {
                    continue
                }
                try save(result, paths: paths, config: config)
                if let chatID = result.chatID {
                    _ = try? await client.send(chatID: chatID, text: result.summary, markup: nil)
                }
                logger.log("設定完成：\(result.provider.id)，\(result.provider.models.count) 個模型，切換成正常模式")
                // 跟 Telegram 確認到這一則為止都處理完了，正常模式從頭拿訊息時才不會再收到一次
                _ = try? await client.getUpdates(offset: offset, timeout: 0)
                return
            }
        }
    }

    /// 把設定結果寫進 config.json 和 .env。.env 原本的內容（Telegram token）留著，同名的 key 換掉
    static func save(_ result: InitResult, paths: AgentPaths, config: Config) throws {
        var config = config
        config.providers = [result.provider]
        try config.save(to: paths.config)

        let existing = (try? String(contentsOfFile: paths.env, encoding: .utf8)) ?? ""
        var lines = existing.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        lines.removeAll { $0.hasPrefix(result.keyName + "=") }
        lines.append("\(result.keyName)=\(result.key)")
        let content = Data((lines.joined(separator: "\n") + "\n").utf8)
        guard
            FileManager.default.createFile(
                atPath: paths.env, contents: content, attributes: [.posixPermissions: 0o600])
        else { throw RuntimeError.message("寫不進 \(paths.env)") }
    }

    /// 用 OpenAI 格式的 `GET /v1/models` 問這個服務商有哪些模型，只拿模型名稱
    static func listModels(baseURL: String, key: String) async throws -> [String] {
        guard let url = URL(string: baseURL + "/v1/models") else {
            throw HTTPError.transport(message: "網址組不出來：\(baseURL)")
        }
        struct ModelList: Decodable {
            struct Model: Decodable { var id: String }
            var data: [Model]
        }
        let request = HTTPRequest(url: url, headers: ["authorization": "Bearer \(key)"], timeout: 30)
        return try await JSONClient().send(request, as: ModelList.self).data.map(\.id)
    }
}

/// `/init` 設定完的結果
struct InitResult: Equatable {
    var provider: Config.Provider
    var keyName: String
    var key: String
    /// 在哪個聊天室設定的，完成訊息送到這裡
    var chatID: String?

    /// 設定完成時給用戶看的摘要
    var summary: String {
        let models = provider.models.enumerated().map { index, entry in
            index == 0 ? "\(entry.model)（預設）" : entry.model
        }
        return """
            設定完成，可以開始對話了。
            服務商：\(provider.id)（\(provider.baseURL ?? "")）
            模型：\(models.joined(separator: "、"))
            之後可以用 /model 切換模型。
            """
    }
}

/// `/init` 在 Telegram 上的一問一答：網址 → API key → 勾選模型 → （判斷不出 API 的模型）選 API。
///
/// 一次處理一筆 Telegram 更新，狀態留在 ``step``。設定完回傳 ``InitResult``，寫檔交給呼叫端。
struct InitFlow {
    enum Step: Equatable {
        case idle
        case askingURL
        case askingKey(url: String)
        case choosing(url: String, key: String, list: TelegramChecklist, messageID: Int64)
        case askingAPI(url: String, key: String, models: [String], apis: [String: String], messageID: Int64)
    }

    var step = Step.idle
    var fetchModels: @Sendable (_ baseURL: String, _ key: String) async throws -> [String]

    static let checklistPrefix = "#init:m:"
    static let apiPrefix = "#init:api:"
    static let apis = ["anthropic", "openai", "gemini"]
    static let askURL = "開始設定模型。\n先輸入服務商的網址，例如 https://api.mixroute.ai"

    /// 處理一筆更新。只理主人的私訊和按鈕，其他的略過。設定完成時回傳結果
    mutating func handle(
        _ update: TelegramUpdate, owners: Set<String>, messenger: some SetupMessenger,
    ) async -> InitResult? {
        if let message = update.message, let from = message.from, let text = message.text,
            message.chat.type == "private", owners.contains(String(from.id))
        {
            let name = message.command?.name ?? ""
            let isInit = name == "/init" || name.hasPrefix("/init@")
            return await receive(
                text: text, isInit: isInit, chatID: String(message.chat.id), messageID: message.messageID,
                messenger: messenger)
        }
        if let query = update.callbackQuery, let message = query.message,
            message.chat.type == "private", owners.contains(String(query.from.id))
        {
            try? await messenger.answer(callbackID: query.id)
            return await press(
                data: query.data ?? "", chatID: String(message.chat.id), messageID: message.messageID,
                messenger: messenger)
        }
        return nil
    }

    /// 收到一則文字訊息
    mutating func receive(
        text: String, isInit: Bool, chatID: String, messageID: Int64, messenger: some SetupMessenger,
    ) async -> InitResult? {
        // 隨時都可以重來
        if isInit {
            step = .askingURL
            await say(Self.askURL, to: chatID, messenger)
            return nil
        }
        switch step {
        case .idle:
            await say(AgentSetup.notReadyReply, to: chatID, messenger)
        case .askingURL:
            guard let url = Self.normalizedURL(text) else {
                await say("網址要是 http:// 或 https:// 開頭，例如 https://api.mixroute.ai", to: chatID, messenger)
                return nil
            }
            step = .askingKey(url: url)
            await say("輸入 API key。讀到後我會馬上刪掉這則訊息。", to: chatID, messenger)
        case .askingKey(let url):
            // key 不要留在聊天紀錄上
            try? await messenger.delete(chatID: chatID, messageID: messageID)
            let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return nil }
            await say("已收到 key（訊息已刪除），正在取得模型清單…", to: chatID, messenger)
            await listModels(url: url, key: key, chatID: chatID, messenger: messenger)
        case .choosing:
            await say("請用上面的按鈕勾選模型，選好按「完成」。", to: chatID, messenger)
        case .askingAPI:
            await say("請用上面的按鈕選 API。", to: chatID, messenger)
        }
        return nil
    }

    /// 拿到網址和 key 後問有哪些模型，送出勾選清單。key 不能用就重問 key，其他錯誤多半是網址不對，重問網址
    mutating func listModels(url: String, key: String, chatID: String, messenger: some SetupMessenger) async {
        do {
            let models = try await fetchModels(url, key).sorted()
            guard !models.isEmpty else {
                step = .askingURL
                await say("\(url) 沒有列出任何模型。請重新輸入網址。", to: chatID, messenger)
                return
            }
            let list = TelegramChecklist(options: models, prefix: Self.checklistPrefix)
            let messageID = await say(Self.choosingText(list), to: chatID, messenger, markup: list.markup)
            step = .choosing(url: url, key: key, list: list, messageID: messageID ?? 0)
        } catch {
            if case HTTPError.status(let code, _) = error, code == 401 || code == 403 {
                await say("這個 key 不能用（HTTP \(code)）。請重新輸入 API key。", to: chatID, messenger)
                return
            }
            step = .askingURL
            await say("取得模型清單失敗（\(Self.brief(error))）。請重新輸入網址。", to: chatID, messenger)
        }
    }

    /// 按下按鈕。只認目前那則訊息上的按鈕，舊的不理
    mutating func press(
        data: String, chatID: String, messageID: Int64, messenger: some SetupMessenger,
    ) async -> InitResult? {
        switch step {
        case .choosing(let url, let key, var list, let current) where current == messageID:
            switch list.handle(data) {
            case .toggled, .paged:
                step = .choosing(url: url, key: key, list: list, messageID: current)
                try? await messenger.edit(
                    chatID: chatID, messageID: current, text: Self.choosingText(list), markup: list.markup)
            case .done:
                guard !list.chosen.isEmpty else {
                    try? await messenger.edit(
                        chatID: chatID, messageID: current,
                        text: Self.choosingText(list) + "\n\n⚠️ 至少要勾一個模型。", markup: list.markup)
                    return nil
                }
                try? await messenger.edit(
                    chatID: chatID, messageID: current,
                    text: "已選擇的模型：\n" + list.chosen.joined(separator: "\n"), markup: .empty)
                let guessed = list.chosen.reduce(into: [String: String]()) { apis, model in
                    apis[model] = Self.guessAPI(model)
                }
                return await resolveAPIs(
                    url: url, key: key, models: list.chosen, apis: guessed, chatID: chatID, messenger)
            case nil:
                break
            }
        case .askingAPI(let url, let key, let models, var apis, let current) where current == messageID:
            let api = String(data.dropFirst(Self.apiPrefix.count))
            guard data.hasPrefix(Self.apiPrefix), Self.apis.contains(api),
                let model = models.first(where: { apis[$0] == nil })
            else { return nil }
            apis[model] = api
            try? await messenger.edit(
                chatID: chatID, messageID: current, text: "「\(model)」用 \(api)", markup: .empty)
            return await resolveAPIs(
                url: url, key: key, models: models, apis: apis, chatID: chatID, messenger)
        default:
            break
        }
        return nil
    }

    /// 還有判斷不出 API 的模型就問下一個；都有了就完成
    mutating func resolveAPIs(
        url: String, key: String, models: [String], apis: [String: String], chatID: String,
        _ messenger: some SetupMessenger,
    ) async -> InitResult? {
        if let unknown = models.first(where: { apis[$0] == nil }) {
            let buttons = Self.apis.map { InlineKeyboardButton(text: $0, callbackData: Self.apiPrefix + $0) }
            let messageID = await say(
                "「\(unknown)」從名稱看不出要用哪種 API，請選一個：", to: chatID, messenger,
                markup: InlineKeyboardMarkup(oneButtonPerRow: buttons))
            step = .askingAPI(url: url, key: key, models: models, apis: apis, messageID: messageID ?? 0)
            return nil
        }
        step = .idle
        let id = Self.providerID(from: url)
        let entries = models.map { Config.ModelEntry(model: $0, api: apis[$0] ?? "openai") }
        return InitResult(
            provider: Config.Provider(id: id, baseURL: url, models: entries),
            keyName: ModelCatalog.keyName(for: id), key: key, chatID: chatID)
    }

    /// 送一則訊息，回傳它的編號。送不出去回 nil（網路問題），流程照樣往下走
    @discardableResult
    func say(
        _ text: String, to chatID: String, _ messenger: some SetupMessenger,
        markup: InlineKeyboardMarkup? = nil,
    ) async -> Int64? {
        try? await messenger.send(chatID: chatID, text: text, markup: markup)
    }

    static func choosingText(_ list: TelegramChecklist) -> String {
        var text = "勾選要用的模型（可以複選，第一個勾的是預設模型），選好按「完成」："
        if list.pageCount > 1 { text += "\n第 \(list.page + 1)/\(list.pageCount) 頁" }
        if !list.chosen.isEmpty { text += "\n已勾選：\(list.chosen.joined(separator: "、"))" }
        return text
    }

    /// 整理用戶輸入的網址：要是 http(s)，去掉結尾的 `/` 和 `/v1`（呼叫時轉接器會自己加）
    static func normalizedURL(_ text: String) -> String? {
        var url = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.hasPrefix("https://") || url.hasPrefix("http://"),
            let host = URL(string: url)?.host, !host.isEmpty
        else { return nil }
        while url.hasSuffix("/") { url.removeLast() }
        if url.hasSuffix("/v1") { url.removeLast(3) }
        return url
    }

    /// 從網址取 provider 的名稱：`https://api.mixroute.ai` → `mixroute`。
    /// 取網域的倒數第二段，只留英文小寫和數字；取不出來就叫 provider
    static func providerID(from url: String) -> String {
        guard let host = URL(string: url)?.host else { return "provider" }
        let labels = host.split(separator: ".").map(String.init)
        guard !labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return "provider" }
        let label = labels.count >= 2 ? labels[labels.count - 2] : labels.first ?? ""
        let id = label.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return id.isEmpty ? "provider" : id
    }

    /// 從模型名稱看要用哪種 API，看不出來回 nil（之後問用戶）
    static func guessAPI(_ model: String) -> String? {
        let name = model.lowercased()
        if name.hasPrefix("claude") { return "anthropic" }
        if name.hasPrefix("gemini") { return "gemini" }
        if name.hasPrefix("gpt") || name.hasPrefix("chatgpt") { return "openai" }
        // o1、o3、o4-mini 這類
        if name.hasPrefix("o"), name.dropFirst().first?.isNumber == true { return "openai" }
        return nil
    }

    /// 錯誤的簡短說明：HTTP 錯誤只講狀態碼，回應本文太長
    static func brief(_ error: any Error) -> String {
        if case HTTPError.status(let code, _) = error { return "HTTP \(code)" }
        return String(error.readableMessage.prefix(100))
    }
}
