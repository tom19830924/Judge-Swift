import Foundation

/// 代理人資料夾的位置：執行位置的 `.judge/<代理人名稱>/`。
/// 一律用執行位置的 .judge，找不到就報錯，不會去別的地方找。
///
/// `.judge` 底下的資料夾都是代理人。之後要放所有代理人共用的東西，
/// 用檔案或 `.` 開頭的名稱，才不會跟代理人混在一起（所以代理人名稱不能用 `.` 開頭）。
public struct AgentPaths: Sendable {
    public let home: String
    public let name: String
    public let dir: String

    public var config: String { dir + "/config.json" }
    public var env: String { dir + "/.env" }
    public var identity: String { dir + "/IDENTITY.md" }
    /// 對話紀錄的資料庫
    public var db: String { dir + "/judge.db" }
    /// 正在跑的程式，防止同一個代理人同時跑兩個
    public var pid: String { dir + "/judge.pid" }

    public init(home: String, name: String) throws {
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else {
            throw RuntimeError.message("代理人名稱不合法：\(name)")
        }
        self.home = home
        self.name = name
        self.dir = home + "/" + name
    }

    /// 執行位置底下的 .judge。沒有就報錯，請用戶換個目錄執行。
    public static func resolveHome(
        cwd: String = FileManager.default.currentDirectoryPath,
        fileManager: FileManager = .default,
    ) throws -> String {
        let path = cwd + "/.judge"
        guard isDirectory(path, fileManager: fileManager) else {
            throw RuntimeError.message("這裡沒有 .judge 資料夾：\(cwd)\n請到有 .judge 的目錄執行。")
        }
        return path
    }

    /// 列出 judge 資料夾底下有哪些代理人。資料夾裡要有 config.json 才算：
    /// 空的、或還沒設定好的資料夾不算，`judge run` 才會進入初始化流程
    public static func listAgents(home: String, fileManager: FileManager = .default) -> [String] {
        let names = (try? fileManager.contentsOfDirectory(atPath: home)) ?? []
        return names.filter { name in
            isAgent(home + "/" + name, fileManager: fileManager) && !name.hasPrefix(".")
        }.sorted()
    }

    /// 這個資料夾是一個代理人：有 config.json
    static func isAgent(_ dir: String, fileManager: FileManager = .default) -> Bool {
        isDirectory(dir, fileManager: fileManager) && fileManager.fileExists(atPath: dir + "/config.json")
    }

    static func isDirectory(_ path: String, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
