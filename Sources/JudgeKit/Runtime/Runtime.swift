import Foundation
import Foundry

/// 程式進入點的實作：解析參數、讀設定、組裝、開始收訊息。
public enum Runtime {
    /// 組好但還沒開始跑的代理人。拆出來是為了讓「準備」可以單獨測試，不用真的連線。
    public struct Launch: Sendable {
        public var agent: Agent
        public var channel: any Channel
        /// 啟動時要報告的一行訊息
        public var banner: String
    }

    public static func run(
        arguments: [String],
        cwd: String = FileManager.default.currentDirectoryPath,
        logger: Logger = .standard,
    ) async throws {
        let launch = try await prepare(arguments: arguments, cwd: cwd, logger: logger)
        logger.log(launch.banner)
        let agent = launch.agent
        // 先更新指令選單：整份覆蓋，把上一版留下的舊指令蓋掉。
        // 註冊不上不影響對話，記一行就好，不要讓代理人起不來
        do {
            try await launch.channel.setCommands(Agent.commands)
        } catch {
            logger.log("指令選單註冊失敗：\(error.readableMessage)")
        }
        // 先接回舊對話再開始收訊息，重啟的通知才不會夾在新訊息中間
        await agent.restoreAll()
        try await launch.channel.start { incoming in
            await agent.handleMessage(incoming)
        }
    }

    /// 解析參數、讀設定、組裝出代理人。不會發出任何網路請求。
    public static func prepare(
        arguments: [String],
        cwd: String = FileManager.default.currentDirectoryPath,
        logger: Logger = .standard,
    ) async throws -> Launch {
        let home = try AgentPaths.resolveHome(cwd: cwd)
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
        // 機密不傳給子程序：指令跑起來的程式看不到 API key 和 bot token
        let secretKeys = (provider.fields + channelKind.fields).filter(\.secret).map(\.key)
        let store = try await SessionStore(path: paths.db)
        let agent = Agent(
            model: model,
            channel: channel,
            store: store,
            tools: DefaultTools.all(workdir: cwd, secretKeys: secretKeys),
            maxSteps: config.steps,
            logger: logger,
        ) {
            SystemPrompt(identityPath: identityPath, channelName: channelName).text
        }

        return Launch(
            agent: agent,
            channel: channel,
            // 啟動只報一行，確認跑起來了、用的是哪個代理人和模型
            banner: "Judge 已啟動：\(paths.name)（\(channelName) × \(model.model)）\n工作目錄：\(cwd)",
        )
    }

    static func agentsHint(home: String) -> String {
        let agents = AgentPaths.listAgents(home: home)
        let list = agents.isEmpty ? "（沒有任何代理人）" : agents.joined(separator: "、")
        return "judge 資料夾：\(home)\n可用的代理人：\(list)"
    }
}
