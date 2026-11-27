import Foundation
import Foundry
import JudgeCore

/// 程式進入點的實作：解析參數、讀設定、組裝、開始收訊息。
public enum Runtime {
    public static func run(arguments: [String], logger: Logger = .standard) async throws {
        let home = try AgentPaths.resolveHome()
        guard let name = arguments.first, !name.hasPrefix("-") else {
            throw RuntimeError.message("用法：judge <代理人名稱>\n\(agentsHint(home: home))")
        }
        let paths = try AgentPaths(home: home, name: name)
        guard FileManager.default.fileExists(atPath: paths.dir) else {
            throw RuntimeError.message("找不到代理人「\(name)」（\(paths.dir)）\n\(agentsHint(home: home))")
        }

        // 只讀代理人資料夾的 .env，機密直接傳給需要的人，不寫進程序的環境變數
        let secrets = DotEnv.load(from: paths.env)
        let config = try Config.load(from: paths.config)

        let provider = try Registry.provider(id: config.provider.id)
        let channelKind = try Registry.channel(id: config.channel.id)
        let model = try provider.create(
            provider.fields.resolve(
                stored: config.provider.settings, secrets: secrets, owner: provider.displayName))
        let channel = try channelKind.create(
            channelKind.fields.resolve(
                stored: config.channel.settings, secrets: secrets, owner: channelKind.displayName),
            logger,
        )

        let identityPath = paths.identity
        let channelName = channelKind.displayName
        let agent = Agent(model: model, channel: channel, logger: logger) {
            buildSystemPrompt(identity: readIdentity(at: identityPath), channelName: channelName)
        }

        // 啟動只報一行，確認跑起來了、用的是哪個代理人和模型
        logger.log("Judge 已啟動：\(paths.name)（\(channelName) × \(model.model)）")

        try await channel.start { incoming in
            await agent.handleMessage(incoming)
        }
    }

    static func agentsHint(home: String) -> String {
        let agents = AgentPaths.listAgents(home: home)
        let list = agents.isEmpty ? "（沒有任何代理人）" : agents.joined(separator: "、")
        return "judge 資料夾：\(home)\n可用的代理人：\(list)"
    }
}
