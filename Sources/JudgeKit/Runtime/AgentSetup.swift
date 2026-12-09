import Foundation
import Foundry
import HTTPKit
import TelegramKit

/// 建立代理人的初始化流程，從終端機到 Telegram 都在這裡。
///
/// 1. 資料夾裡一個代理人都沒有時，在終端機問 Telegram bot token、代理人名稱和主人的 Telegram 帳號編號，
///    寫出 `.env` 和 `config.json`（``run(cwd:)``）。
/// 2. 還沒設定模型的代理人照樣讓機器人上線，進入設定模式，在 Telegram 用 `/init` 設定模型
///    （``serve(paths:logger:)``，在 AgentSetup+Telegram.swift）。設定完成就交給正常模式，程式不用重啟。
///
/// 還沒設定模型的 `config.json`，`providers` 是空的。`Config.load` 會擋這種設定檔，
/// 所以這裡自己讀，不經過它的檢查。
struct AgentSetup {
    /// 一般的輸入（代理人名稱）。回 nil 表示輸入已經結束
    var input: () -> String?
    /// 不顯示內容的輸入（token），參數是提示文字。回 nil 表示輸入已經結束；按 Ctrl+C 丟錯
    var secretInput: (_ prompt: String) throws -> String?
    var output: (String) -> Void
    /// 檢查 token 能不能用，回傳 bot 的 username
    var verifyToken: (_ token: String) async throws -> String

    /// 接著終端機的版本
    static var terminal: AgentSetup {
        AgentSetup(
            input: { readLine() },
            secretInput: readSecret,
            output: { print($0) },
            verifyToken: { token in
                let me = try await TelegramClient(token: token).getMe()
                return me.username ?? String(me.id)
            },
        )
    }

    /// 名稱只收英文字母、數字、`-`、`_`，第一個字要是英文字母或數字
    static func isValidName(_ name: String) -> Bool {
        let letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        let alphanumeric = CharacterSet(charactersIn: letters)
        let allowed = CharacterSet(charactersIn: letters + "-_")
        guard let first = name.unicodeScalars.first, name.count <= 64 else { return false }
        return alphanumeric.contains(first) && name.unicodeScalars.allSatisfy(allowed.contains)
    }

    /// 問完、寫好設定檔，回傳建立的代理人名稱
    /// - Throws: ``RuntimeError`` 如果輸入已經結束（沒有人可以回答），或寫不進檔案
    func run(cwd: String) async throws -> String {
        output("這裡還沒有任何代理人，先建立一個。\n")
        let (token, botName) = try await askToken()
        let name = try askName(home: cwd + "/.judge")
        let owner = try askOwner()
        let paths = try AgentPaths(home: cwd + "/.judge", name: name)
        try write(paths: paths, token: token, owner: owner)
        output(
            """

            已建立代理人「\(name)」（Telegram：@\(botName)）：
              \(paths.env)
              \(paths.config)

            機器人上線中。還沒設定模型，之後在 Telegram 用 /init 設定（還沒做好）。

            """)
        return name
    }

    func askToken() async throws -> (token: String, botName: String) {
        while true {
            let prompt = "Telegram bot token（在 Telegram 找 @BotFather 建立 bot 取得，輸入時只顯示 *）："
            guard let answer = try secretInput(prompt) else { throw ended }
            let token = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            do {
                let botName = try await verifyToken(token)
                output("已連上 @\(botName)\n")
                return (token, botName)
            } catch {
                output("\(Self.tokenProblem(error))\n請再輸入一次。")
            }
        }
    }

    /// token 檢查失敗的原因，講成用戶看得懂的話
    static func tokenProblem(_ error: any Error) -> String {
        // token 格式不對或不存在時，Telegram 回 401（Unauthorized）或 404（Not Found）
        if case HTTPError.status(let code, _) = error, code == 401 || code == 404 {
            return "Telegram 不認得這個 token，請確認是從 @BotFather 複製的完整 token。"
        }
        return "這個 token 不能用：\(error.readableMessage)"
    }

    func askName(home: String) throws -> String {
        while true {
            output("代理人名稱（英文字母、數字、- 或 _，例如 judge）：")
            guard let answer = input() else { throw ended }
            let name = answer.trimmingCharacters(in: .whitespaces)
            guard Self.isValidName(name) else {
                output("名稱只能用英文字母、數字、- 或 _，而且第一個字要是英文字母或數字。")
                continue
            }
            // 空的、或沒有 config.json 的資料夾不算代理人，可以直接拿來用
            guard !AgentPaths.isAgent(home + "/" + name) else {
                output("「\(name)」已經有了，換一個名稱。")
                continue
            }
            return name
        }
    }

    /// 問主人的 Telegram 帳號編號。寫進白名單，機器人只聽這個帳號的私訊
    func askOwner() throws -> String {
        while true {
            output("你的 Telegram 帳號編號（在 Telegram 傳訊息給 @userinfobot 可以查到，是一串數字）：")
            guard let answer = input() else { throw ended }
            let id = answer.trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, id.count <= 20, id.allSatisfy(\.isASCII), id.allSatisfy(\.isNumber) else {
                output("帳號編號是一串數字，例如 123456789。")
                continue
            }
            return id
        }
    }

    /// 建資料夾、寫 .env 和 config.json。資料夾和 .env 只有自己讀得到，裡面有 token
    func write(paths: AgentPaths, token: String, owner: String) throws {
        let files = FileManager.default
        let privateFolder: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try files.createDirectory(
            atPath: paths.home, withIntermediateDirectories: true, attributes: privateFolder)
        try files.createDirectory(
            atPath: paths.dir, withIntermediateDirectories: true, attributes: privateFolder)

        let env = Data("TELEGRAM_BOT_TOKEN=\(token)\n".utf8)
        let privateFile: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        guard files.createFile(atPath: paths.env, contents: env, attributes: privateFile) else {
            throw RuntimeError.message("寫不進 \(paths.env)")
        }

        // 還沒有模型：之後在 Telegram 上設定
        let channel = Config.Selection(id: "telegram", settings: ["allowedUserIds": .string(owner)])
        try Config(providers: [], channel: channel).save(to: paths.config)
    }

    var ended: RuntimeError { RuntimeError.message("沒有輸入了，結束。") }

    // MARK: - 設定模式

    /// 這個代理人還沒設定模型（`providers` 是空的）。設定檔讀不到或格式不對時回 false，交給正常的啟動流程報錯
    static func needsSetup(_ paths: AgentPaths) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: paths.config)),
            let config = try? JSONDecoder().decode(Config.self, from: data)
        else { return false }
        return config.providers.isEmpty
    }

    // MARK: - 輸入 token

    /// 讀一行，每打一個字只顯示一個 `*`：看得到自己有沒有打、打了幾個字，但不露出內容。
    /// 不是終端機時（例如 Xcode 的主控台）退回一般的讀法，會看得到輸入。
    /// - Throws: ``RuntimeError`` 如果按了 Ctrl+C
    static func readSecret(prompt: String) throws -> String? {
        var original = termios()
        guard isatty(STDIN_FILENO) != 0, tcgetattr(STDIN_FILENO, &original) == 0 else {
            print(prompt)
            return readLine()
        }
        // 關掉整行輸入和回顯，自己畫 *；Ctrl+C 也變成一般的按鍵自己處理，終端機才一定會被還原
        var raw = original
        raw.c_lflag &= ~tcflag_t(ICANON | ECHO | ISIG)
        withUnsafeMutableBytes(of: &raw.c_cc) { cc in
            cc[Int(VMIN)] = 1
            cc[Int(VTIME)] = 0
        }
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        defer { tcsetattr(STDIN_FILENO, TCSAFLUSH, &original) }

        let write = { (text: String) in FileHandle.standardOutput.write(Data(text.utf8)) }
        // 跟其他問題一樣，提示一行、輸入從下一行開始
        write(prompt + "\n")
        var line = MaskedLine()
        while true {
            var buffer = [UInt8](repeating: 0, count: 256)
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            guard count > 0 else {
                write("\n")
                return nil
            }
            // 貼上時一次會讀到好幾個字，逐一處理
            for byte in buffer[0..<count] {
                switch line.feed(byte) {
                case .echo(let text): write(text)
                case .done(let text):
                    write("\n")
                    return text
                case .cancelled:
                    write("\n")
                    throw RuntimeError.message("已取消。")
                case .ended:
                    write("\n")
                    return nil
                case nil: break
                }
            }
        }
    }

    /// 一個一個收按鍵送來的位元組，決定要畫什麼。跟終端機無關，好測
    struct MaskedLine {
        private(set) var bytes: [UInt8] = []
        /// 正在略過方向鍵這類 ESC 開頭的控制序列
        private var skippingEscape = false

        enum Action: Equatable {
            /// 畫在畫面上（* 或刪掉一個 *）
            case echo(String)
            /// 按了 Enter，輸入完成
            case done(String)
            /// 按了 Ctrl+C
            case cancelled
            /// 一個字都沒打就按 Ctrl+D
            case ended
        }

        mutating func feed(_ byte: UInt8) -> Action? {
            if skippingEscape {
                // 控制序列在 ESC [ 之後，以 @～~ 之間的字元結尾
                if byte != 0x5B, (0x40...0x7E).contains(byte) { skippingEscape = false }
                return nil
            }
            switch byte {
            case 0x0D, 0x0A: return .done(String(decoding: bytes, as: UTF8.self))
            case 0x03: return .cancelled
            case 0x04: return bytes.isEmpty ? .ended : nil
            case 0x7F, 0x08:
                guard !bytes.isEmpty else { return nil }
                // 刪掉最後一個字：中文這類多位元組的字要整個刪掉
                while let last = bytes.popLast(), last & 0xC0 == 0x80 {}
                return .echo("\u{8} \u{8}")
            case 0x1B:
                skippingEscape = true
                return nil
            case ..<0x20: return nil
            default:
                bytes.append(byte)
                // 多位元組字的後續位元組不另外畫 *，一個字只畫一個
                return byte & 0xC0 == 0x80 ? nil : .echo("*")
            }
        }
    }
}
