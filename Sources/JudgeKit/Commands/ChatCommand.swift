import Foundation
import Foundry

/// 用戶打出來、不經過模型的一句指令（`/new`、`/resume`…）。
///
/// 跟 ``Tool`` 同一套寫法：每個指令一個型別，加指令只要新增一個型別並放進
/// ``CommandRouter/standard``，指令選單從那份清單產生，不會有「選單列了卻做不到」的情況。
protocol ChatCommand: Sendable {
    /// 指令選單上的名稱和說明
    var spec: Command { get }
    /// - Parameters:
    ///   - argument: 指令名之後的文字，前後空白已經去掉
    ///   - context: 回覆用戶、讀寫對話用
    func run(argument: String, context: CommandContext) async
}

/// 指令跑起來的環境。指令只透過這裡碰對話和通訊軟體，不用認識 ``Agent``。
struct CommandContext: Sendable {
    let chatID: String
    let conversations: Conversations
    let channel: any Channel
    /// 每個聊天室目前用的服務商。/providers 換它、/status 顯示它，
    /// 需要問模型的指令（例如 /rename 取名）也用它，問答不會寫進對話
    let models: ModelSelection
    let typing: TypingIndicator

    /// 回覆用戶。送不出去也沒有別的地方可以報，所以不丟錯。
    func reply(_ text: String, buttons: [ChoiceButton] = []) async {
        try? await channel.send(chatID: chatID, text: text, buttons: buttons)
    }
}

/// 依名稱把指令交給對應的 ``ChatCommand``。
struct CommandRouter: Sendable {
    let commands: [any ChatCommand]

    /// 代理人支援的指令，順序就是選單上的順序。
    ///
    /// 沒有「停止」：中止是狀態訊息上的按鈕（``ControlAction/stop``），不是要打出來的指令。
    /// 指令名只能用 ASCII 英數和底線，這是 Telegram 認定指令的規則。
    static let standard = CommandRouter(commands: [
        NewCommand(),
        ResumeCommand(),
        RenameCommand(),
        ProvidersCommand(),
        StatusCommand(),
    ])

    /// 註冊成通訊軟體的指令選單
    var menu: [Command] { commands.map(\.spec) }

    /// 執行一句指令。名稱大小寫敏感：`/New` 不是 `/new`，照樣回「不認識的指令」。
    func run(_ invocation: CommandInvocation, context: CommandContext) async {
        guard let command = commands.first(where: { $0.spec.name == invocation.name }) else {
            await context.reply("不認識的指令：/\(invocation.name)")
            return
        }
        await command.run(argument: invocation.argument, context: context)
    }
}
