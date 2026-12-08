import Foundation
import Foundry

/// /rename：幫目前這段對話改名。帶名稱就直接用，不帶就請模型取。
///
/// 請模型那次是獨立於對話之外的一次性請求，問答都不寫進對話紀錄，
/// 所以之後的每一輪推論看不到它（理由見 ``SessionTitle/request(for:)``）。
struct RenameCommand: ChatCommand {
    let spec = Command(name: "rename", description: "幫目前的對話取名稱，不帶名稱就由模型取")

    func run(argument: String, context: CommandContext) async {
        guard let session = await context.conversations.current(chatID: context.chatID),
            !session.history.isEmpty
        else {
            await context.reply("目前沒有對話內容，無法命名。")
            return
        }

        var title = SessionTitle.from(argument)
        if argument.isEmpty {
            guard let suggested = await suggestTitle(for: session.history, context: context) else { return }
            title = suggested
        }

        do {
            try await context.conversations.rename(chatID: context.chatID, title: title)
        } catch {
            await context.reply("改名失敗：\(error.readableMessage)")
            return
        }
        await context.reply("已命名為：\(title)")
    }

    /// 請模型取名。失敗或沒給出名稱時已經告訴用戶了，回傳 nil
    func suggestTitle(for history: [Message], context: CommandContext) async -> String? {
        let typing = context.typing.start(chatID: context.chatID)
        defer { typing.cancel() }
        let title: String
        do {
            let model = await context.models.current(chatID: context.chatID).client
            let response = try await model.complete(SessionTitle.request(for: history))
            title = SessionTitle.cleaned(response.text)
        } catch {
            await context.reply("取名失敗：\(error.readableMessage)")
            return nil
        }
        guard !title.isEmpty else {
            await context.reply("模型沒有給出名稱，再試一次，或打 /rename 名稱 自己指定。")
            return nil
        }
        return title
    }
}
