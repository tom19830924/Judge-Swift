import Foundation
import JudgeCore

/// 程式進入點的實作：解析參數、讀設定、組裝、開始收訊息。
public enum Runtime {
    public static func run(arguments: [String]) async throws {
        let home = try AgentPaths.resolveHome()
        guard let name = arguments.first, !name.hasPrefix("-") else {
            throw RuntimeError.message("用法：judge <代理人名稱>\n\(agentsHint(home: home))")
        }
        let paths = try AgentPaths(home: home, name: name)
        guard FileManager.default.fileExists(atPath: paths.dir) else {
            throw RuntimeError.message("找不到代理人「\(name)」（\(paths.dir)）\n\(agentsHint(home: home))")
        }

        // 只讀代理人資料夾的 .env，專案根目錄的 .env 不讀
        DotEnv.load(from: paths.env)
        let config = try Config.load(from: paths.config)
        let model = try Assembly.makeModel(config: config)
        let channel = try Assembly.makeChannel(config: config)
        let channelName = Assembly.channelName(id: config.channel.id)

        let identityPath = paths.identity
        let logger = Logger.standard
        let agent = Agent(model: model, channel: channel, logger: logger) {
            buildSystemPrompt(identity: readIdentity(at: identityPath), channelName: channelName)
        }

        let identity = readIdentity(at: identityPath)
        logger.log("Judge 已啟動：\(paths.name)（\(config.provider.id) × \(channelName)）")
        logger.log("代理人資料夾：\(paths.dir)")
        logger.log("工作目錄：\(FileManager.default.currentDirectoryPath)")
        logger.log("模型：\(model.model)")
        logger.log("身分 \(identity.count) 字")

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
