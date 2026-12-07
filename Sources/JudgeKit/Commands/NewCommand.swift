import Foundation

/// /new：離開目前這段，下一則訊息開新的一段。
///
/// 不在這裡就開：收到第一則訊息才開，空的對話才不會留在 /resume 的清單裡。
struct NewCommand: ChatCommand {
    let spec = Command(name: "new", description: "開新的對話")

    func run(argument: String, context: CommandContext) async {
        await context.conversations.close(chatID: context.chatID)
        await context.reply("✨ 已開新的對話。之前的對話都還在，打 /resume 可以切回去。")
    }
}
