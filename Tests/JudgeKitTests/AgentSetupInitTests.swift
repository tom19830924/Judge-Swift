import Foundation
import HTTPKit
import TelegramKit
import Testing

@testable import JudgeKit

@Suite("在 Telegram 用 /init 設定模型")
struct AgentSetupInitTests {
    /// 假的 Telegram：記下送出、改寫、刪除的訊息，送出的訊息編號從 100 往上
    actor Messenger: SetupMessenger {
        struct Sent: Equatable {
            var id: Int64
            var text: String
            var markup: InlineKeyboardMarkup?
        }

        var sent: [Sent] = []
        var edits: [(id: Int64, text: String, markup: InlineKeyboardMarkup)] = []
        var deleted: [Int64] = []
        var answered: [String] = []

        func send(chatID: String, text: String, markup: InlineKeyboardMarkup?) async throws -> Int64 {
            let id = Int64(100 + sent.count)
            sent.append(Sent(id: id, text: text, markup: markup))
            return id
        }

        func edit(chatID: String, messageID: Int64, text: String, markup: InlineKeyboardMarkup) async throws {
            edits.append((messageID, text, markup))
        }

        func delete(chatID: String, messageID: Int64) async throws { deleted.append(messageID) }
        func answer(callbackID: String) async throws { answered.append(callbackID) }
        var lastText: String { sent.last?.text ?? "" }
    }

    static let owner = TelegramUser(id: 42)
    static let chat = TelegramChat(id: 42, type: "private")

    /// 主人打了一句話，id 是那則訊息的編號
    func typed(_ text: String, id: Int64 = 1, from user: TelegramUser = owner) -> TelegramUpdate {
        let entities =
            text.hasPrefix("/")
            ? [TelegramMessageEntity(type: "bot_command", offset: 0, length: text.utf16.count)] : nil
        let message = TelegramMessage(
            messageID: id, text: text, from: user, chat: Self.chat, entities: entities)
        return TelegramUpdate(updateID: id, message: message)
    }

    /// 主人按了某則訊息上的按鈕
    func pressed(_ data: String, on messageID: Int64) -> TelegramUpdate {
        let message = TelegramMessage(messageID: messageID, chat: Self.chat)
        let query = TelegramCallbackQuery(id: "cb", from: Self.owner, message: message, data: data)
        return TelegramUpdate(updateID: 0, callbackQuery: query)
    }

    func flow(models: [String] = ["gpt-6", "claude-opus-5", "gemini-4"]) -> InitFlow {
        InitFlow { _, _ in models }
    }

    func run(_ flow: inout InitFlow, _ updates: [TelegramUpdate], _ messenger: Messenger) async -> InitResult?
    {
        var result: InitResult?
        for update in updates {
            result = await flow.handle(update, owners: ["42"], messenger: messenger) ?? result
        }
        return result
    }

    @Test("網址 → key（刪掉那則）→ 勾選模型 → 完成，第一個勾的是預設")
    func happyPath() async throws {
        var flow = flow()
        let messenger = Messenger()
        _ = await run(
            &flow, [typed("/init"), typed("https://api.mixroute.ai/v1/"), typed("sk-1", id: 7)], messenger)
        #expect(await messenger.deleted == [7])
        // 清單排序後是 claude、gemini、gpt；勾選清單是送出的第 4 則（編號 103）
        let list = try #require(await messenger.sent.last)
        #expect(list.markup?.rows.first?.first?.text == "☐ claude-opus-5")

        let result = await run(
            &flow,
            [
                pressed("#init:m:t2", on: list.id), pressed("#init:m:t0", on: list.id),
                pressed("#init:m:done", on: list.id),
            ],
            messenger)
        let done = try #require(result)
        #expect(done.provider.id == "mixroute")
        #expect(done.provider.baseURL == "https://api.mixroute.ai")
        #expect(done.provider.models.map(\.model) == ["gpt-6", "claude-opus-5"])
        #expect(done.provider.models.map(\.api) == ["openai", "anthropic"])
        #expect(done.keyName == "MIXROUTE_API_KEY")
        #expect(done.key == "sk-1")
        #expect(done.summary.contains("gpt-6（預設）"))
        // 勾選時原地改寫同一則，完成時收掉按鈕
        let edits = await messenger.edits
        #expect(edits.allSatisfy { $0.id == list.id })
        #expect(edits.last?.markup == .empty)
        #expect(await messenger.answered.count == 3)
    }

    @Test("沒打 /init 時說明怎麼開始；不是主人的訊息不理")
    func idleAndStrangers() async {
        var flow = flow()
        let messenger = Messenger()
        _ = await run(&flow, [typed("你好")], messenger)
        #expect(await messenger.lastText == AgentSetup.notReadyReply)
        _ = await run(&flow, [typed("/init", from: TelegramUser(id: 9))], messenger)
        #expect(await messenger.sent.count == 1)
        #expect(flow.step == .idle)
    }

    @Test("網址不對就再問；key 被拒（401）就重問 key；其他錯誤重問網址")
    func retries() async {
        let messenger = Messenger()
        var flow = InitFlow { _, key in
            if key == "bad" { throw HTTPError.status(code: 401, body: "{}") }
            if key == "down" { throw HTTPError.status(code: 404, body: "") }
            return ["gpt-6"]
        }
        _ = await run(&flow, [typed("/init"), typed("api.mixroute.ai")], messenger)
        #expect(await messenger.lastText.contains("http:// 或 https://"))
        _ = await run(&flow, [typed("https://x.ai"), typed("bad", id: 3)], messenger)
        #expect(await messenger.lastText.contains("這個 key 不能用（HTTP 401）"))
        #expect(flow.step == .askingKey(url: "https://x.ai"))
        _ = await run(&flow, [typed("down", id: 4)], messenger)
        #expect(await messenger.lastText.contains("取得模型清單失敗（HTTP 404）"))
        #expect(flow.step == .askingURL)
        #expect(await messenger.deleted == [3, 4])
    }

    @Test("一個都沒勾就按完成會提醒；舊訊息上的按鈕不理")
    func requiresSelection() async throws {
        var flow = flow()
        let messenger = Messenger()
        _ = await run(&flow, [typed("/init"), typed("https://x.ai"), typed("k")], messenger)
        let list = try #require(await messenger.sent.last)
        #expect(await run(&flow, [pressed("#init:m:done", on: list.id)], messenger) == nil)
        #expect(await messenger.edits.last?.text.contains("至少要勾一個模型") == true)
        _ = await run(&flow, [pressed("#init:m:t0", on: 1)], messenger)
        #expect(await messenger.edits.count == 1)
    }

    @Test("名稱看不出 API 的模型，完成後逐一問")
    func asksUnknownAPI() async throws {
        var flow = flow(models: ["mystery", "claude-x"])
        let messenger = Messenger()
        _ = await run(&flow, [typed("/init"), typed("https://x.ai"), typed("k")], messenger)
        let list = try #require(await messenger.sent.last)
        _ = await run(
            &flow, [pressed("#init:m:t1", on: list.id), pressed("#init:m:done", on: list.id)], messenger)
        let question = try #require(await messenger.sent.last)
        #expect(question.text.contains("「mystery」從名稱看不出"))
        let result = await run(&flow, [pressed("#init:api:gemini", on: question.id)], messenger)
        #expect(result?.provider.models == [Config.ModelEntry(model: "mystery", api: "gemini")])
    }

    @Test("過程中隨時可以打 /init 重來")
    func restarts() async {
        var flow = flow()
        let messenger = Messenger()
        _ = await run(&flow, [typed("/init"), typed("https://x.ai"), typed("/init")], messenger)
        #expect(flow.step == .askingURL)
        #expect(await messenger.lastText == InitFlow.askURL)
    }

    @Test("寫檔：config.json 換上 provider，.env 保留 token、加上 key")
    func savesResult() throws {
        let dir = NSTemporaryDirectory() + "judge-init-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let paths = try AgentPaths(home: dir, name: "judge")
        try FileManager.default.createDirectory(atPath: paths.dir, withIntermediateDirectories: true)
        try "TELEGRAM_BOT_TOKEN=T\nMIXROUTE_API_KEY=old\n".write(
            toFile: paths.env, atomically: true, encoding: .utf8)
        let config = Config(
            providers: [], channel: Config.Selection(id: "telegram", settings: ["allowedUserIds": "42"]))
        let provider = Config.Provider(
            id: "mixroute", baseURL: "https://x.ai",
            models: [Config.ModelEntry(model: "gpt-6", api: "openai")])
        try AgentSetup.save(
            InitResult(provider: provider, keyName: "MIXROUTE_API_KEY", key: "new"), paths: paths,
            config: config)

        #expect(
            try String(contentsOfFile: paths.env, encoding: .utf8)
                == "TELEGRAM_BOT_TOKEN=T\nMIXROUTE_API_KEY=new\n")
        let saved = try Config.load(from: paths.config)
        #expect(saved.providers == [provider])
        #expect(saved.channel.settings["allowedUserIds"] == "42")
        #expect(!AgentSetup.needsSetup(paths))
    }

    @Test("網址整理、provider 名稱、從名稱猜 API")
    func helpers() {
        #expect(InitFlow.normalizedURL(" https://api.mixroute.ai/v1/ ") == "https://api.mixroute.ai")
        #expect(InitFlow.normalizedURL("ftp://x") == nil)
        #expect(InitFlow.providerID(from: "https://api.mixroute.ai") == "mixroute")
        #expect(InitFlow.providerID(from: "https://linkai.llc") == "linkai")
        #expect(InitFlow.providerID(from: "http://127.0.0.1:8080") == "provider")
        #expect(InitFlow.guessAPI("claude-opus-5") == "anthropic")
        #expect(InitFlow.guessAPI("GPT-6.1") == "openai")
        #expect(InitFlow.guessAPI("o4-mini") == "openai")
        #expect(InitFlow.guessAPI("gemini-4-argon") == "gemini")
        #expect(InitFlow.guessAPI("deepseek-v4") == nil)
    }
}
