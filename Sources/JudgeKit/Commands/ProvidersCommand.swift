import Foundation
import Foundry

/// /providers：沒帶參數就列出設定檔裡的服務商（各自現在用的模型）讓用戶選，帶編號就換過去。
/// 清單最下面有「➕ 新增服務商」（`/providers add`）：跟 `/init` 一樣問網址 → key → 選模型 → 推理設定，
/// 加進設定檔後直接換到這一家。
///
/// 換的是這個聊天室目前用的服務商（``ModelSelection``）。
/// 指令跟訊息排在同一個佇列裡，模型正在跑的話會等那一輪做完才換，不會換到一半。
struct ProvidersCommand: ChatCommand {
    let spec = Command(name: "providers", description: "換這個聊天室用的服務商，或新增一家")

    static let addArgument = "add"
    /// 新增服務商那份選單的按鈕 data 開頭：以指令名開頭，按下去才會交回這個指令
    static let addPrefix = "providers:add:"

    func run(argument: String, context: CommandContext) async {
        if argument == Self.addArgument {
            await startAdding(context: context)
            return
        }
        let options = await context.models.catalog.options
        let current = await context.models.index(chatID: context.chatID)
        guard !argument.isEmpty else {
            await showList(options, current: current, context: context)
            return
        }
        // 編號就是清單上的順序，也是設定檔裡列出來的順序
        guard let number = Int(argument), options.indices.contains(number - 1) else {
            await context.reply("沒有編號 \(argument) 的服務商。打 /providers 看清單。")
            return
        }
        let chosen = options[number - 1]
        guard number - 1 != current else {
            await context.reply("已經在用：\(chosen.label)")
            return
        }
        await context.models.select(number - 1, chatID: context.chatID)
        await context.reply("已換成：\(chosen.label)，下一輪開始生效。")
    }

    /// 按鈕顯示服務商和模型名稱，按下去送出的是 `/providers 編號`：callback_data 只有 64 bytes
    func showList(_ options: [ModelOption], current: Int, context: CommandContext) async {
        var buttons = options.enumerated().map { index, option in
            ChoiceButton(
                label: "\(index == current ? "▶ " : "")\(option.label)", payload: "/\(spec.name) \(index + 1)"
            )
        }
        if context.settings != nil {
            buttons.append(ChoiceButton(label: "➕ 新增服務商", payload: "/\(spec.name) \(Self.addArgument)"))
        }
        // 文字刻意寫長：桌面版 Telegram 會把按鈕壓縮成訊息文字的寬度
        await context.reply(
            "選擇這個聊天室要用的服務商（後面是它現在用的模型）。▶ 是目前用的，換了之後下一輪開始生效。",
            buttons: buttons)
    }

    // MARK: - 新增服務商

    func key(_ context: CommandContext) -> String { "providers:add:\(context.chatID)" }

    func startAdding(context: CommandContext) async {
        guard let settings = context.settings else {
            await context.reply("這個代理人沒有設定檔，沒辦法新增服務商。")
            return
        }
        var flow = InitFlow(
            fetchModels: settings.fetchModels, prefix: Self.addPrefix, restart: "/providers",
            askURL: "新增服務商。\n先輸入服務商的網址，例如 https://api.mixroute.ai")
        await flow.begin(chatID: context.chatID, channel: context.channel)
        await context.menus.set(key(context), flow)
        // 接下來用戶打的網址和 key 交給這個指令，不送給模型
        await context.expectInput(spec.name)
    }

    func receive(_ incoming: IncomingMessage, context: CommandContext) async {
        await advance(with: incoming, context: context)
    }

    func press(_ press: MenuPress, context: CommandContext) async {
        guard press.data.hasPrefix(Self.addPrefix) else { return }
        let incoming = IncomingMessage(chatID: context.chatID, userID: "", text: "", menu: press)
        await advance(with: incoming, context: context)
    }

    /// 把一則回答交給新增服務商的流程，看結果決定存回去、結束，還是完成
    func advance(with incoming: IncomingMessage, context: CommandContext) async {
        guard var flow = await context.menus.get(key(context), as: InitFlow.self) else { return }
        let result = await flow.handle(incoming, channel: context.channel)
        guard let result else {
            if flow.step == .idle {
                // 用戶取消了（選單開著時打字）
                await context.menus.set(key(context), nil)
                await context.expectInput(nil)
            } else {
                await context.menus.set(key(context), flow)
            }
            return
        }
        await context.menus.set(key(context), nil)
        await context.expectInput(nil)
        guard let settings = context.settings else { return }
        do {
            let option = try settings.addProvider(result)
            await context.models.add(option)
            await context.models.select(provider: option.provider, chatID: context.chatID)
            await context.reply("已新增並換成：\(option.label)，下一輪開始生效。")
        } catch {
            await context.reply("新增服務商失敗：\(error.readableMessage)")
        }
    }
}
