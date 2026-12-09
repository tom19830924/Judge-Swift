import Foundation
import HTTPKit
import TestSupport
import Testing

@testable import JudgeKit

@Suite("在 Telegram 用 /init 設定模型")
struct AgentSetupInitTests {
    func flow(models: [String] = ["gpt-6", "claude-opus-5", "gemini-4"]) -> InitFlow {
        InitFlow { _, _ in models }
    }

    /// 主人打了一句話（白名單由 TelegramChannel 過濾，這裡不用管）。斜線開頭的當成指令
    func typed(_ text: String, id: String = "1") -> IncomingMessage {
        let command =
            text.hasPrefix("/") ? CommandInvocation(name: String(text.dropFirst()), argument: "") : nil
        return IncomingMessage(chatID: "42", userID: "42", text: text, command: command, messageID: id)
    }

    /// 主人按了某份選單上的按鈕
    func pressed(_ data: String, on menu: String = "menu-0") -> IncomingMessage {
        IncomingMessage(chatID: "42", userID: "42", text: "", menu: MenuPress(messageID: menu, data: data))
    }

    func run(
        _ flow: inout InitFlow, _ messages: [IncomingMessage], _ channel: FakeChannel
    ) async
        -> InitResult?
    {
        var result: InitResult?
        for message in messages {
            result = await flow.handle(message, channel: channel) ?? result
        }
        return result
    }

    @Test("網址 → key（刪掉那則）→ 從選單選一個模型，看名稱判斷 API")
    func happyPath() async throws {
        var flow = flow()
        let channel = FakeChannel()
        _ = await run(
            &flow, [typed("/init"), typed("https://api.mixroute.ai/v1/"), typed("sk-1", id: "7")], channel)
        #expect(await channel.deleted == ["7"])
        // 清單照名稱排序：claude、gemini、gpt
        let menu = try #require(await channel.menus.first?.last)
        #expect(menu.rows.map { $0.map(\.label) } == [["claude-opus-5"], ["gemini-4"], ["gpt-6"]])

        // 選了模型之後接著問推理力度（GPT 只問力度），同一則選單
        #expect(await run(&flow, [pressed("init:c2")], channel) == nil)
        #expect(await channel.menus.first?.last?.text.contains("推理力度") == true)
        let done = try #require(await run(&flow, [pressed("init:effort:default")], channel))
        #expect(done.provider.id == "mixroute")
        #expect(done.provider.baseURL == "https://api.mixroute.ai")
        #expect(done.provider.model == Config.ModelEntry(model: "gpt-6", api: "openai"))
        #expect(done.keyName == "MIXROUTE_API_KEY")
        #expect(done.key == "sk-1")
        #expect(done.chatID == "42")
        #expect(done.summary.contains("模型：gpt-6"))
        // 選定後同一則選單改成結果、收掉按鈕
        let last = try #require(await channel.menus.first?.last)
        #expect(last.text == "已選擇：gpt-6（力度：預設）")
        #expect(last.rows.isEmpty)
        #expect(flow.step == .idle)
    }

    @Test("模型多就分頁，換頁時改寫同一則；別份選單的按鈕不理")
    func pages() async throws {
        var flow = flow(models: (1...10).map { "gpt-\($0)" })
        let channel = FakeChannel()
        _ = await run(&flow, [typed("/init"), typed("https://x.ai"), typed("k")], channel)
        #expect(await channel.menus[0].last?.text.contains("第 1/2 頁") == true)
        _ = await run(&flow, [pressed("init:p1")], channel)
        #expect(await channel.menus[0].last?.text.contains("第 2/2 頁") == true)
        _ = await run(&flow, [pressed("init:c0", on: "menu-9")], channel)
        #expect(await channel.menus[0].count == 2, "送出一次、換頁改寫一次；別份選單的按鈕不會再改寫")
    }

    @Test("名稱看不出 API 的模型，同一則選單接著問要用哪種 API")
    func asksUnknownAPI() async throws {
        var flow = flow(models: ["mystery"])
        let channel = FakeChannel()
        _ = await run(&flow, [typed("/init"), typed("https://x.ai"), typed("k")], channel)
        #expect(await run(&flow, [pressed("init:c0")], channel) == nil)
        let question = try #require(await channel.menus.first?.last)
        #expect(question.text.contains("「mystery」從名稱看不出"))
        #expect(
            question.rows.map { $0.map(\.data) } == [
                ["init:api:anthropic"], ["init:api:openai"], ["init:api:gemini"],
            ])
        _ = await run(&flow, [pressed("init:api:gemini")], channel)
        let result = await run(&flow, [pressed("init:effort:high")], channel)
        #expect(
            result?.provider.model
                == Config.ModelEntry(model: "mystery", api: "gemini", options: ["effort": "high"]))
        #expect(await channel.menus.count == 1, "選 API 也是改寫同一則")
    }

    @Test("沒打 /init 時說明怎麼開始")
    func idle() async {
        var flow = flow()
        let channel = FakeChannel()
        _ = await run(&flow, [typed("你好")], channel)
        #expect(await channel.sentTexts == [AgentSetup.notReadyReply])
        #expect(flow.step == .idle)
    }

    @Test("網址不對就再問；key 被拒（401）就重問 key；其他錯誤重問網址")
    func retries() async {
        let channel = FakeChannel()
        var flow = InitFlow { _, key in
            if key == "bad" { throw HTTPError.status(code: 401, body: "{}") }
            if key == "down" { throw HTTPError.status(code: 404, body: "") }
            return ["gpt-6"]
        }
        _ = await run(&flow, [typed("/init"), typed("api.mixroute.ai")], channel)
        #expect(await channel.sentTexts.last?.contains("http:// 或 https://") == true)
        _ = await run(&flow, [typed("https://x.ai"), typed("bad", id: "3")], channel)
        #expect(await channel.sentTexts.last?.contains("這個 key 不能用（HTTP 401）") == true)
        #expect(flow.step == .askingKey(url: "https://x.ai"))
        _ = await run(&flow, [typed("down", id: "4")], channel)
        #expect(await channel.sentTexts.last?.contains("取得模型清單失敗（HTTP 404）") == true)
        #expect(flow.step == .askingURL)
        #expect(await channel.deleted == ["3", "4"])
    }

    @Test("選單開著時打字：流程回到還沒開始，舊選單的按鈕不理（按鈕由 TelegramChannel 收掉）")
    func typingCancelsMenu() async {
        var flow = flow()
        let channel = FakeChannel()
        _ = await run(&flow, [typed("/init"), typed("https://x.ai"), typed("k"), typed("算了")], channel)
        #expect(flow.step == .idle)
        #expect(await channel.sentTexts.last?.contains("已取消設定") == true)
        #expect(await run(&flow, [pressed("init:c0")], channel) == nil)
    }

    @Test("選單開著時重打 /init：從頭開始")
    func restartWhileMenuOpen() async {
        var flow = flow()
        let channel = FakeChannel()
        _ = await run(&flow, [typed("/init"), typed("https://x.ai"), typed("k"), typed("/init")], channel)
        #expect(flow.step == .askingURL)
        #expect(await channel.sentTexts.last == InitFlow.defaultAskURL)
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
            id: "mixroute", baseURL: "https://x.ai", model: Config.ModelEntry(model: "gpt-6", api: "openai"))
        try AgentSetup.save(
            InitResult(provider: provider, keyName: "MIXROUTE_API_KEY", key: "new", chatID: "42"),
            paths: paths, config: config)

        #expect(
            try String(contentsOfFile: paths.env, encoding: .utf8)
                == "TELEGRAM_BOT_TOKEN=T\nMIXROUTE_API_KEY=new\n")
        let saved = try Config.load(from: paths.config)
        #expect(saved.providers == [provider])
        #expect(saved.channel.settings["allowedUserIds"] == "42")
        #expect(!AgentSetup.needsSetup(paths))
    }

    @Test("設定完成就停止收訊息，交出結果")
    func waitsForSetup() async throws {
        let channel = FakeChannel(incoming: [
            typed("/init"), typed("https://x.ai"), typed("k"), pressed("init:c0"),
            pressed("init:effort:default"),
        ])
        let session = InitSession(flow: flow(models: ["gpt-6"]))
        let result = try await AgentSetup.waitForSetup(channel: channel, session: session)
        #expect(result.provider.model.model == "gpt-6")
    }

    @Test("網址整理、provider 名稱、從名稱猜 API")
    func helpers() {
        #expect(InitFlow.normalizedURL(" https://api.mixroute.ai/v1/ ") == "https://api.mixroute.ai")
        #expect(InitFlow.normalizedURL("ftp://x") == nil)
        #expect(InitFlow.providerID(from: "https://api.mixroute.ai") == "mixroute")
        #expect(InitFlow.providerID(from: "https://linkai.llc") == "linkai")
        #expect(InitFlow.providerID(from: "http://127.0.0.1:8080") == "provider")
        #expect(Config.ModelEntry.guessAPI(for: "claude-opus-5") == "anthropic")
        #expect(Config.ModelEntry.guessAPI(for: "GPT-6.1") == "openai")
        #expect(Config.ModelEntry.guessAPI(for: "o4-mini") == "openai")
        #expect(Config.ModelEntry.guessAPI(for: "gemini-4-argon") == "gemini")
        #expect(Config.ModelEntry.guessAPI(for: "deepseek-v4") == nil)
    }
}
