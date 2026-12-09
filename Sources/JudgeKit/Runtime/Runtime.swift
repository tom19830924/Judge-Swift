import Foundation
import Foundry
import OpenAIKit

/// 命令列要做的事。照命令列工具的慣例，動作在前、對象在後，選項用 `-` 開頭。
public enum CommandLineAction: Sendable, Equatable {
    /// `judge run [代理人]`。沒寫名稱是 nil，啟動時再看資料夾裡有幾個代理人（``Runtime/defaultAgent(cwd:)``）
    case run(agent: String?)
    /// `judge login <代理人> [--provider <id>]`：用 ChatGPT 帳號登入
    case login(agent: String, provider: String?)
    /// `judge help`、`judge -h`、`judge --help`
    case help
}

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

    /// 解析命令列，執行對應的動作。
    /// - Parameters:
    ///   - arguments: 不含程式名稱的參數
    ///   - cwd: 執行位置，底下要有 `.judge`
    ///   - logger: 啟動代理人時用的 log
    ///   - output: 說明這類正常輸出印在哪裡
    /// - Throws: ``RuntimeError`` 如果參數不對（訊息裡附用法），或啟動失敗
    public static func main(
        arguments: [String],
        cwd: String = FileManager.default.currentDirectoryPath,
        logger: Logger = .standard,
        output: @Sendable (String) -> Void = { print($0) },
    ) async throws {
        switch try parse(arguments, cwd: cwd) {
        case .help:
            output(usage(cwd: cwd))
        case .run(let agent):
            // 沒寫名稱、資料夾裡也一個代理人都沒有：在終端機建立第一個，建好就上線
            let name: String
            if let chosen = try agent ?? defaultAgent(cwd: cwd) {
                name = chosen
            } else {
                name = try await AgentSetup.terminal.run(cwd: cwd)
            }
            try await run(agent: name, cwd: cwd, logger: logger)
        case .login(let agent, let provider):
            try await login(agent: agent, provider: provider, cwd: cwd, output: output)
        }
    }

    /// 解析命令列。看不懂的一律丟錯，訊息附上用法：猜錯比報錯更糟。
    /// 什麼都沒打也算錯：說明照樣印出來，但結束碼要是失敗，腳本才分得出來。
    public static func parse(_ arguments: [String], cwd: String) throws -> CommandLineAction {
        guard let action = arguments.first else {
            throw RuntimeError.message(usage(cwd: cwd))
        }
        let rest = Array(arguments.dropFirst())
        switch action {
        case "help", "-h", "--help":
            try requireNoExtra(rest, cwd: cwd)
            return .help
        case "run":
            // 名稱可以省略；選項開頭的不算名稱，交給下面當成多打的參數報錯
            let agent = rest.first.flatMap { $0.hasPrefix("-") ? nil : $0 }
            try requireNoExtra(agent == nil ? rest : Array(rest.dropFirst()), cwd: cwd)
            return .run(agent: agent)
        case "login":
            guard let agent = rest.first, !agent.hasPrefix("-") else {
                throw RuntimeError.message("login 後面要接代理人名稱\n\n\(usage(cwd: cwd))")
            }
            var options = Array(rest.dropFirst())
            var provider: String?
            if options.first == "--provider" {
                guard options.count >= 2, !options[1].hasPrefix("-") else {
                    throw RuntimeError.message("--provider 後面要接 provider 的 id\n\n\(usage(cwd: cwd))")
                }
                provider = options[1]
                options.removeFirst(2)
            }
            try requireNoExtra(options, cwd: cwd)
            return .login(agent: agent, provider: provider)
        default:
            // 多半是照舊寫法直接打代理人名稱，直接告訴他新的寫法
            throw RuntimeError.message(
                "不認識的動作：\(action)。要啟動代理人請打：judge run \(action)\n\n\(usage(cwd: cwd))")
        }
    }

    static func requireNoExtra(_ extra: [String], cwd: String) throws {
        guard extra.isEmpty else {
            throw RuntimeError.message("多了不認識的參數：\(extra.joined(separator: " "))\n\n\(usage(cwd: cwd))")
        }
    }

    /// 說明。找得到 `.judge` 時順便列出有哪些代理人，找不到就只印用法
    public static func usage(cwd: String) -> String {
        let lines = """
            用法：
              judge run [代理人]                          啟動代理人（只有一個代理人時可以省略名稱）
              judge login <代理人> [--provider <id>]      用 ChatGPT 帳號登入（auth 是 chatgpt 的 provider）
              judge help                                  顯示這份說明（也可以打 -h 或 --help）
            """
        guard let home = try? AgentPaths.resolveHome(cwd: cwd) else { return lines }
        return lines + "\n\n" + agentsHint(home: home)
    }

    /// `judge run` 沒寫名稱時要啟動哪一個：資料夾裡剛好一個就用它，好幾個就在終端機讓用戶挑。
    /// - Parameters:
    ///   - cwd: 執行位置，底下要有 `.judge`
    ///   - choose: 讓用戶從清單挑一個（標題、選項），預設是終端機選單；測試換成假的
    /// - Returns: 要啟動的代理人名稱；一個代理人都沒有時回 nil（要進入初始化流程）
    /// - Throws: ``RuntimeError`` 如果用戶沒有選
    static func defaultAgent(
        cwd: String,
        choose: (_ title: String, _ options: [String]) throws -> String = TerminalMenu.choose,
    ) throws -> String? {
        let agents = (try? AgentPaths.resolveHome(cwd: cwd)).map { AgentPaths.listAgents(home: $0) } ?? []
        switch agents.count {
        case 0:
            return nil
        case 1:
            return agents[0]
        default:
            return try choose("這裡有好幾個代理人，請選要啟動哪一個：", agents)
        }
    }

    public static func run(
        agent: String,
        cwd: String = FileManager.default.currentDirectoryPath,
        logger: Logger = .standard,
    ) async throws {
        // 還沒設定模型的代理人，先交給初始化流程讓機器人上線；在 Telegram 設定完才回來，
        // 接著往下用正常模式啟動，程式不用重啟
        let paths = try AgentPaths(home: AgentPaths.resolveHome(cwd: cwd), name: agent)
        if AgentSetup.needsSetup(paths) {
            try await AgentSetup.serve(paths: paths, logger: logger)
        }
        let launch = try await prepare(agent: agent, cwd: cwd, logger: logger)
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

    /// 讀設定、組裝出代理人。不會發出任何網路請求。
    public static func prepare(
        agent name: String,
        cwd: String = FileManager.default.currentDirectoryPath,
        logger: Logger = .standard,
    ) async throws -> Launch {
        let home = try AgentPaths.resolveHome(cwd: cwd)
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

        let loginCommand: @Sendable (String) -> String = { "judge login \(name) --provider \($0)" }
        let catalog = try ModelCatalog.build(
            providers: config.providers, secrets: secrets, authDirectory: paths.dir,
            loginCommand: loginCommand)
        let channelKind = try Registry.channel(id: config.channel.id)
        let channel = try channelKind.create(
            channelKind.fields.resolve(
                stored: config.channel.settings, secrets: secrets, owner: channelKind.displayName),
            logger,
        )

        let identityPath = paths.identity
        let channelName = channelKind.displayName
        // 機密不傳給子程序：指令跑起來的程式看不到 API key 和 bot token
        let secretKeys = catalog.secretKeys + channelKind.fields.filter(\.secret).map(\.key)
        let store = try await SessionStore(path: paths.db, logger: logger)
        let commands = ShellProcessRegistry()
        let agent = Agent(
            models: ModelSelection(catalog: catalog),
            channel: channel,
            store: store,
            tools: DefaultTools.all(workdir: cwd, secretKeys: secretKeys, registry: commands),
            maxSteps: config.steps,
            logger: logger,
            settings: AgentSettings(
                configPath: paths.config, envPath: paths.env, authDirectory: paths.dir,
                loginCommand: loginCommand),
        ) {
            SystemPrompt(identityPath: identityPath, channelName: channelName).text
        }

        launched = true
        return Launch(
            agent: agent,
            channel: channel,
            commands: commands,
            lock: lock,
            // 啟動只報一行，確認跑起來了、用的是哪個代理人和預設模型
            banner: "Judge 已啟動：\(paths.name)（\(channelName) × \(catalog.defaultOption.label)，"
                + "共 \(catalog.options.count) 個服務商）\n工作目錄：\(cwd)"
                + catalog.loginRequired.map {
                    "\n⚠️ \($0) 還沒登入，用到它的模型會失敗：judge login \(name) --provider \($0)"
                }
                .joined(),
        )
    }

    // MARK: - 登入

    /// 用 ChatGPT 帳號登入：印出網址和代碼，等用戶在網頁上登入完成，把 token 存進代理人資料夾。
    ///
    /// 不佔代理人的鎖：judge 正在跑的時候也能登入。它不用重啟，
    /// 下次用到這個 provider 時讀不到 token、或被拒絕時會重讀檔案。
    public static func login(
        agent name: String, provider: String?, cwd: String = FileManager.default.currentDirectoryPath,
        output: @Sendable (String) -> Void = { print($0) }, auth: ChatGPTAuth = ChatGPTAuth(),
    ) async throws {
        let home = try AgentPaths.resolveHome(cwd: cwd)
        let paths = try AgentPaths(home: home, name: name)
        guard FileManager.default.fileExists(atPath: paths.dir) else {
            throw RuntimeError.message("找不到代理人「\(name)」（\(paths.dir)）\n\(agentsHint(home: home))")
        }
        let target = try loginTarget(in: try Config.load(from: paths.config).providers, requested: provider)
        let code = try await auth.requestDeviceCode()
        output(
            """
            用 ChatGPT 帳號登入 \(target.id)：
              1. 打開 \(ChatGPTAuth.verificationURL)
              2. 輸入代碼：\(code.userCode)
            代碼 15 分鐘內有效，登入完成後這裡會自動繼續……
            """)
        let tokens = try await auth.waitForLogin(code)
        let path = ModelCatalog.tokenPath(for: target.id, in: paths.dir)
        try ChatGPTSession.save(tokens, to: path)
        output("登入完成，token 存在 \(path)。judge 正在跑的話不用重啟，下次用到 \(target.id) 時會自己讀。")
    }

    /// 要登入哪個 provider。沒指定時，設定檔裡剛好只有一個要登入的才自動選它，有好幾個就要指定
    static func loginTarget(in providers: [Config.Provider], requested: String?) throws -> Config.Provider {
        if let requested {
            guard let found = providers.first(where: { $0.id == requested }) else {
                throw RuntimeError.message(
                    "設定檔裡沒有 provider「\(requested)」。有的是：\(providers.map(\.id).joined(separator: "、"))")
            }
            guard found.usesChatGPTLogin else {
                throw RuntimeError.message(
                    "\(requested) 不是用 ChatGPT 登入的 provider（它的 auth 要設成 \(Config.Provider.chatGPTAuth)）")
            }
            return found
        }
        let candidates = providers.filter(\.usesChatGPTLogin)
        switch candidates.count {
        case 0:
            throw RuntimeError.message(
                "設定檔裡沒有要登入的 provider。要用 ChatGPT 帳號的話，在 provider 加上 \"auth\": \"chatgpt\"")
        case 1:
            return candidates[0]
        default:
            throw RuntimeError.message(
                "有好幾個要登入的 provider（\(candidates.map(\.id).joined(separator: "、"))），用 --provider 指定是哪一個")
        }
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
