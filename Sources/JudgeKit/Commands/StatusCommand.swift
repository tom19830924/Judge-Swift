import Foundation

/// /status：目前用的模型和這段對話的狀況
struct StatusCommand: ChatCommand {
    let spec = Command(name: "status", description: "看目前的模型和對話")

    func run(argument: String, context: CommandContext) async {
        var lines = ["模型：\(context.model.model)"]
        if let session = await context.conversations.current(chatID: context.chatID) {
            lines.append("目前這段：\(session.label)")
            if let tokens = session.info.lastInputTokens {
                lines.append("上次送出：約 \(tokens) token")
            }
        } else {
            lines.append("目前這段：還沒開始（下一則訊息會開新的一段）")
        }
        await context.reply(lines.joined(separator: "\n"))
    }
}
