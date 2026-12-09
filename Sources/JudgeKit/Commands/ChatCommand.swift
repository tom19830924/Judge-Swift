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
    /// 按了這個指令開的選單上的按鈕（``MenuButton`` 的 data 以「指令名:」開頭）。沒有選單的指令不用實作
    func press(_ press: MenuPress, context: CommandContext) async
    /// 收到用戶打字的回答：這個指令用 ``CommandContext/expectInput`` 登記過在等。沒有要等回答的指令不用實作
    func receive(_ incoming: IncomingMessage, context: CommandContext) async
}

extension ChatCommand {
    func press(_ press: MenuPress, context: CommandContext) async {}
    func receive(_ incoming: IncomingMessage, context: CommandContext) async {}
}

/// 每個聊天室開著的選單的狀態。指令本身沒有狀態，按鈕按下去時從這裡找回當時的選單
actor MenuStates {
    private var states: [String: any Sendable] = [:]

    func get<State: Sendable>(_ key: String, as type: State.Type) -> State? {
        states[key] as? State
    }

    /// 給 nil 就是關掉這份選單
    func set(_ key: String, _ state: (any Sendable)?) {
        states[key] = state
    }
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
    /// 開著的選單的狀態
    let menus: MenuStates
    /// 讀寫 config.json、建新的用戶端（`/models` 用）。測試和沒有設定檔的場合是 nil
    let settings: AgentSettings?
    /// 登記這個指令在等用戶打字回答（給指令名），或不再等（給 nil）。登記後用戶打的字交給
    /// 這個指令的 ``ChatCommand/receive(_:context:)``，不送給模型；用戶下了任何指令就自動取消
    let expectInput: @Sendable (_ command: String?) async -> Void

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
        ModelsCommand(),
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

    /// 用戶打字回答等著的指令
    func receive(_ incoming: IncomingMessage, from name: String, context: CommandContext) async {
        await commands.first { $0.spec.name == name }?.receive(incoming, context: context)
    }

    /// 按了選單按鈕：照 data 開頭的指令名交給開這份選單的指令。找不到就不理
    func press(_ press: MenuPress, context: CommandContext) async {
        let name = press.data.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
        await commands.first { $0.spec.name == name }?.press(press, context: context)
    }
}
