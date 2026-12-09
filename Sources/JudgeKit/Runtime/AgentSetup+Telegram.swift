import Foundation
import Foundry
import HTTPKit

extension AgentSetup {
    /// 還沒開始設定時，收到訊息的回覆
    static let notReadyReply = "這個代理人還沒設定模型。打 /init 開始設定。"

    /// 讓機器人上線，在 Telegram 上用 `/init` 設定模型。設定完成就回傳，由 `Runtime.run` 接著用正常模式啟動。
    ///
    /// 跟正常模式一樣走 ``Channel``（`TelegramChannel`）：只理白名單裡的帳號，選單用 `sendMenu`，
    /// 「同一個聊天室同時只有一則能選」也由它統一處理，這裡不用自己收按鈕。
    ///
    /// 交接給正常模式時不另外跟 Telegram 確認訊息處理完了：最後那次按鈕如果被正常模式再收到一次，
    /// 它不是目前的選單，只會被收掉、接上「已處理」，不會交給指令或模型。
    /// - Throws: ``RuntimeError`` 如果設定檔讀不到、缺 token 或主人的帳號，或同一個代理人已經在跑
    static func serve(paths: AgentPaths, logger: Logger) async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: paths.config))
        let config = try JSONDecoder().decode(Config.self, from: data)
        let lock = try PIDLock.acquire(path: paths.pid)
        defer { lock.release() }
        let kind = try Registry.channel(id: config.channel.id)
        let channel = try kind.create(
            kind.fields.resolve(
                stored: config.channel.settings, secrets: DotEnv.load(from: paths.env),
                owner: kind.displayName),
            logger)
        // 設定模式沒有指令可跑，傳一個空的進去，Ctrl+C 時照樣會放掉鎖
        let interrupts = Runtime.installInterruptHandlers(
            commands: ShellProcessRegistry(), lock: lock, logger: logger)
        defer { for source in interrupts { source.cancel() } }

        logger.log("Judge 已啟動（設定模式）：\(paths.name)，還沒設定模型，在 \(kind.displayName) 打 /init 設定")
        do {
            try await channel.setCommands([Command(name: "init", description: "設定模型")])
        } catch {
            logger.log("指令選單註冊失敗：\(error.readableMessage)")
        }

        let session = InitSession(flow: InitFlow(fetchModels: listModels))
        let result = try await waitForSetup(channel: channel, session: session)
        try save(result, paths: paths, config: config)
        try? await channel.send(chatID: result.chatID, text: result.summary)
        logger.log("設定完成：\(result.provider.id) / \(result.provider.model.model)，切換成正常模式")
    }

    /// 收訊息交給 `/init` 的流程，直到設定完成。完成就停止收訊息，讓正常模式接手
    static func waitForSetup(channel: any Channel, session: InitSession) async throws -> InitResult {
        let (results, continuation) = AsyncStream<InitResult>.makeStream()
        return try await withThrowingTaskGroup(of: InitResult?.self) { group in
            group.addTask {
                try await channel.start { incoming in
                    if let result = await session.handle(incoming, channel: channel) {
                        continuation.yield(result)
                    }
                }
                return nil
            }
            group.addTask {
                for await result in results { return result }
                return nil
            }
            while let next = try await group.next() {
                if let result = next {
                    group.cancelAll()
                    continuation.finish()
                    return result
                }
            }
            throw RuntimeError.message("設定模式意外結束")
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

/// 把 ``InitFlow`` 包成 actor：收訊息的閉包要能共用它，一次處理一則
actor InitSession {
    private var flow: InitFlow

    init(flow: InitFlow) {
        self.flow = flow
    }

    func handle(_ incoming: IncomingMessage, channel: any Channel) async -> InitResult? {
        // 先拿出來改再放回去：actor 的屬性不能直接交給 async 的 mutating 方法。訊息一次只來一則，不會互相蓋掉
        var flow = flow
        let result = await flow.handle(incoming, channel: channel)
        self.flow = flow
        return result
    }
}

/// `/init` 設定完的結果
struct InitResult: Equatable {
    var provider: Config.Provider
    var keyName: String
    var key: String
    /// 在哪個聊天室設定的，完成訊息送到這裡
    var chatID: String

    /// 設定完成時給用戶看的摘要
    var summary: String {
        """
        設定完成，可以開始對話了。
        服務商：\(provider.id)（\(provider.baseURL ?? "")）
        模型：\(provider.model.model)
        """
    }
}

/// `/init` 的一問一答：網址 → API key → 選一個模型 →（名稱看不出 API 時）選 API。
///
/// 一次處理一則訊息，狀態留在 ``step``。選模型和選 API 在同一則選單訊息裡原地改寫。
/// 設定完回傳 ``InitResult``，寫檔交給呼叫端。
struct InitFlow {
    enum Step: Equatable {
        case idle
        case askingURL
        case askingKey(url: String)
        case choosing(url: String, key: String, picker: MenuPicker)
        case askingAPI(url: String, key: String, model: String)
    }

    var step = Step.idle
    /// 選模型那則選單。選 API 也改寫同一則
    var menu: MenuMessage?
    var fetchModels: @Sendable (_ baseURL: String, _ key: String) async throws -> [String]

    static let prefix = "init:"
    static let apis = ["anthropic", "openai", "gemini"]
    static let askURL = "開始設定模型。\n先輸入服務商的網址，例如 https://api.mixroute.ai"

    /// 處理一則訊息（白名單已經由 `TelegramChannel` 過濾過）。設定完成時回傳結果
    mutating func handle(_ incoming: IncomingMessage, channel: any Channel) async -> InitResult? {
        let chatID = incoming.chatID
        if let press = incoming.menu {
            return await pressed(press, chatID: chatID, channel: channel)
        }
        // 選單開著時打字或下指令：選單的按鈕 `TelegramChannel` 已經收掉了，這裡只要讓流程回到起點
        let menuWasOpen: Bool
        switch step {
        case .choosing, .askingAPI: menuWasOpen = true
        default: menuWasOpen = false
        }
        if menuWasOpen { menu = nil }
        // 隨時都可以重來
        if incoming.command?.name == "init" {
            step = .askingURL
            await say(Self.askURL, to: chatID, channel)
            return nil
        }
        if menuWasOpen {
            step = .idle
            await say("已取消設定。打 /init 重新開始。", to: chatID, channel)
            return nil
        }
        switch step {
        case .idle, .choosing, .askingAPI:
            await say(AgentSetup.notReadyReply, to: chatID, channel)
        case .askingURL:
            guard let url = Self.normalizedURL(incoming.text) else {
                await say("網址要是 http:// 或 https:// 開頭，例如 https://api.mixroute.ai", to: chatID, channel)
                return nil
            }
            step = .askingKey(url: url)
            await say("輸入 API key。讀到後我會馬上刪掉這則訊息。", to: chatID, channel)
        case .askingKey(let url):
            // key 不要留在聊天紀錄上
            if let messageID = incoming.messageID {
                try? await channel.deleteMessage(chatID: chatID, messageID: messageID)
            }
            let key = incoming.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return nil }
            await say("已收到 key（訊息已刪除），正在取得模型清單…", to: chatID, channel)
            await listModels(url: url, key: key, chatID: chatID, channel: channel)
        }
        return nil
    }

    /// 拿到網址和 key 後問有哪些模型，送出選單。key 不能用就重問 key，其他錯誤多半是網址不對，重問網址
    mutating func listModels(url: String, key: String, chatID: String, channel: any Channel) async {
        do {
            let models = try await fetchModels(url, key).sorted()
            guard !models.isEmpty else {
                step = .askingURL
                await say("\(url) 沒有列出任何模型。請重新輸入網址。", to: chatID, channel)
                return
            }
            let picker = MenuPicker(options: models, prefix: Self.prefix)
            menu = try? await channel.sendMenu(
                chatID: chatID, text: Self.choosingText(picker), rows: picker.rows)
            step = .choosing(url: url, key: key, picker: picker)
        } catch {
            if case HTTPError.status(let code, _) = error, code == 401 || code == 403 {
                await say("這個 key 不能用（HTTP \(code)）。請重新輸入 API key。", to: chatID, channel)
                return
            }
            step = .askingURL
            await say("取得模型清單失敗（\(Self.brief(error))）。請重新輸入網址。", to: chatID, channel)
        }
    }

    /// 按下選單上的按鈕。只認目前那則選單（`TelegramChannel` 也擋過一次）
    mutating func pressed(_ press: MenuPress, chatID: String, channel: any Channel) async -> InitResult? {
        guard let menu, menu.id == press.messageID else { return nil }
        switch step {
        case .choosing(let url, let key, var picker):
            switch picker.handle(press.data) {
            case .paged:
                step = .choosing(url: url, key: key, picker: picker)
                await menu.update(Self.choosingText(picker), picker.rows)
            case .chosen(let model):
                guard let api = Config.ModelEntry.guessAPI(for: model) else {
                    step = .askingAPI(url: url, key: key, model: model)
                    await menu.update(Self.apiQuestion(model), Self.apis.map { [Self.apiButton($0)] })
                    return nil
                }
                await menu.update("已選擇：\(model)", [])
                return finish(url: url, key: key, model: model, api: api, chatID: chatID)
            case nil:
                break
            }
        case .askingAPI(let url, let key, let model):
            let head = Self.prefix + "api:"
            let api = String(press.data.dropFirst(head.count))
            guard press.data.hasPrefix(head), Self.apis.contains(api) else { return nil }
            await menu.update("已選擇：\(model)（\(api)）", [])
            return finish(url: url, key: key, model: model, api: api, chatID: chatID)
        default:
            break
        }
        return nil
    }

    /// 都問完了：組出設定結果，回到還沒開始的狀態
    mutating func finish(url: String, key: String, model: String, api: String, chatID: String) -> InitResult {
        step = .idle
        menu = nil
        let id = Self.providerID(from: url)
        return InitResult(
            provider: Config.Provider(id: id, baseURL: url, model: Config.ModelEntry(model: model, api: api)),
            keyName: ModelCatalog.keyName(for: id), key: key, chatID: chatID)
    }

    /// 送一則訊息。送不出去（網路問題）也照樣往下走
    func say(_ text: String, to chatID: String, _ channel: any Channel) async {
        try? await channel.send(chatID: chatID, text: text)
    }

    static func apiButton(_ api: String) -> MenuButton {
        MenuButton(label: api, data: prefix + "api:" + api)
    }

    static func apiQuestion(_ model: String) -> String {
        "「\(model)」從名稱看不出要用哪種 API，請選一個："
    }

    static func choosingText(_ picker: MenuPicker) -> String {
        var text = "選擇要用的模型："
        if picker.pageCount > 1 { text += "\n第 \(picker.page + 1)/\(picker.pageCount) 頁" }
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

    /// 錯誤的簡短說明：HTTP 錯誤只講狀態碼，回應本文太長
    static func brief(_ error: any Error) -> String {
        if case HTTPError.status(let code, _) = error { return "HTTP \(code)" }
        return String(error.readableMessage.prefix(100))
    }
}
