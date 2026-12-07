import Foundation
import Foundry

/// 程式進入點的實作：解析參數、讀設定、組裝、開始收訊息。
public enum Runtime {
    /// 組好但還沒開始跑的代理人。拆出來是為了讓「準備」可以單獨測試，不用真的連線。
    public struct Launch: Sendable {
        public var agent: Agent
        public var channel: any Channel
        /// 正在執行的指令。整個程式被中斷時要先把它們收掉。
        public var commands: ShellProcessRegistry
        /// 這個代理人的佔用鎖，結束時要放掉
        public var lock: PIDLock
        /// 啟動時要報告的一行訊息
        public var banner: String
    }

    public static func run(
        arguments: [String],
        cwd: String = FileManager.default.currentDirectoryPath,
        logger: Logger = .standard,
    ) async throws {
        let launch = try await prepare(arguments: arguments, cwd: cwd, logger: logger)
        defer { launch.lock.release() }
        logger.log(launch.banner)
        let agent = launch.agent
        // defer 讓這些來源活到函式結束為止：被釋放掉的話訊號就沒人接了
        let interrupts = installInterruptHandlers(
            commands: launch.commands, lock: launch.lock, logger: logger)
        defer { for source in interrupts { source.cancel() } }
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
        // 佔住這個代理人。要在開資料庫和連線之前：被擋下來的那個不該碰到 judge.db，
        // 更不該去搶 bot token
        let lock = try PIDLock.acquire(path: paths.pid)
        // 取鎖之後任何一步失敗都要放掉：設定寫錯而起不來的話，鎖留著會讓下一次啟動
        // 多繞一圈殘留檔的判斷
        var launched = false
        defer { if !launched { lock.release() } }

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
        let store = try await SessionStore(path: paths.db, logger: logger)
        let commands = ShellProcessRegistry()
        let agent = Agent(
            model: model,
            channel: channel,
            store: store,
            tools: DefaultTools.all(workdir: cwd, secretKeys: secretKeys, registry: commands),
            maxSteps: config.steps,
            logger: logger,
        ) {
            SystemPrompt(identityPath: identityPath, channelName: channelName).text
        }

        launched = true
        return Launch(
            agent: agent,
            channel: channel,
            commands: commands,
            lock: lock,
            // 啟動只報一行，確認跑起來了、用的是哪個代理人和模型
            banner: "Judge 已啟動：\(paths.name)（\(channelName) × \(model.model)）\n工作目錄：\(cwd)",
        )
    }

    /// 讓 Ctrl+C（SIGINT）和 SIGTERM 先把正在跑的指令整串殺掉，再結束自己。
    ///
    /// 不接這兩個訊號的話，judge 當場死掉，而它叫起來的指令在各自獨立的程序群組裡，
    /// 收不到終端機的 Ctrl+C，會變成孤兒繼續跑完（`swift build` 就是這樣跑完的）。
    /// 把子程序放進獨立群組的代價就是得自己轉發中斷，這裡就是在付那個代價。
    ///
    /// 要先把預設處置關掉（`SIG_IGN`），否則程式會當場結束，輪不到這裡的處理。
    /// 子程序不會繼承這個設定——Foundation 開子程序時會把訊號處置重設回預設——
    /// 所以指令本身照樣收得到 SIGTERM，逾時那條路的「客氣地喊停」不受影響。
    ///
    /// 退出碼照 Unix 慣例用 128 加訊號編號：Ctrl+C 是 130、SIGTERM 是 143。
    static func installInterruptHandlers(
        commands: ShellProcessRegistry, lock: PIDLock, logger: Logger
    ) -> [DispatchSourceSignal] {
        [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(
                signal: number, queue: DispatchQueue(label: "judge.interrupt"))
            source.setEventHandler {
                let name = number == SIGINT ? "Ctrl+C" : "SIGTERM"
                let killed = commands.killAll(reason: "judge 收到 \(name)，已中止")
                // exit 不會跑 defer，鎖得在這裡自己放掉
                lock.release()
                logger.log(
                    killed > 0
                        ? "收到 \(name)，已終止 \(killed) 個正在執行的指令，結束。"
                        : "收到 \(name)，結束。")
                exit(128 + number)
            }
            source.resume()
            return source
        }
    }

    static func agentsHint(home: String) -> String {
        let agents = AgentPaths.listAgents(home: home)
        let list = agents.isEmpty ? "（沒有任何代理人）" : agents.joined(separator: "、")
        return "judge 資料夾：\(home)\n可用的代理人：\(list)"
    }
}
