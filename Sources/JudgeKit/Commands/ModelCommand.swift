import Foundation
import Foundry

/// /model：沒帶參數就列出設定檔裡的模型讓用戶選，帶編號就換過去。
///
/// 換的是這個聊天室目前用的模型（``ModelSelection``），只存在記憶體，重啟後回到預設。
/// 指令跟訊息排在同一個佇列裡，模型正在跑的話會等那一輪做完才換，不會換到一半。
struct ModelCommand: ChatCommand {
    let spec = Command(name: "model", description: "換這個聊天室用的模型")

    func run(argument: String, context: CommandContext) async {
        let options = context.models.catalog.options
        let current = await context.models.index(chatID: context.chatID)
        guard !argument.isEmpty else {
            await showList(options, current: current, context: context)
            return
        }
        // 編號就是清單上的順序，也是設定檔裡列出來的順序
        guard let number = Int(argument), options.indices.contains(number - 1) else {
            await context.reply("沒有編號 \(argument) 的模型。打 /model 看清單。")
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

    /// 按鈕顯示模型名稱，按下去送出的是 `/model 編號`：callback_data 只有 64 bytes
    func showList(_ options: [ModelOption], current: Int, context: CommandContext) async {
        let buttons = options.enumerated().map { index, option in
            ChoiceButton(
                label: "\(index == current ? "▶ " : "")\(option.label)", payload: "/\(spec.name) \(index + 1)"
            )
        }
        // 文字刻意寫長：桌面版 Telegram 會把按鈕壓縮成訊息文字的寬度
        await context.reply(
            "選擇這個聊天室要用的模型。▶ 是目前用的，換了之後下一輪開始生效，重啟後回到預設的第一個。",
            buttons: buttons)
    }
}
