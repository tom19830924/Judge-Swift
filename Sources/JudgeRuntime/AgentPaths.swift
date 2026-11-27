import Foundation

/// 代理人資料夾的位置。
/// judge 資料夾的決定順序：環境變數 JUDGE_HOME → 執行位置的 .judge。兩個都沒有就報錯，不會去別的地方找。
public struct AgentPaths: Sendable {
    public let home: String
    public let name: String
    public let dir: String

    public var config: String { dir + "/config.json" }
    public var env: String { dir + "/.env" }
    public var identity: String { dir + "/IDENTITY.md" }
    public var memory: String { dir + "/MEMORY.md" }

    public init(home: String, name: String) throws {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
            throw RuntimeError.message("代理人名稱不合法：\(name)")
        }
        self.home = home
        self.name = name
        self.dir = home + "/agents/" + name
    }

    /// JUDGE_HOME 指定就用它（相對路徑以執行位置為基準），否則用執行位置的 .judge。
    /// JUDGE_HOME 指到不存在的地方要報錯，不要默默換一個位置。
    public static func resolveHome(
        cwd: String = FileManager.default.currentDirectoryPath,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default,
    ) throws -> String {
        if let home = environment["JUDGE_HOME"], !home.isEmpty {
            let path = absolute(home, cwd: cwd)
            guard isDirectory(path, fileManager: fileManager) else {
                throw RuntimeError.message("JUDGE_HOME 指的資料夾不存在：\(path)")
            }
            return path
        }
        let path = cwd + "/.judge"
        guard isDirectory(path, fileManager: fileManager) else {
            throw RuntimeError.message(
                "這裡沒有 .judge 資料夾：\(cwd)\n請到有 .judge 的目錄執行，或用 JUDGE_HOME 指定位置。")
        }
        return path
    }

    /// 列出 judge 資料夾底下有哪些代理人，給錯誤訊息用
    public static func listAgents(home: String, fileManager: FileManager = .default) -> [String] {
        let agentsDir = home + "/agents"
        let names = (try? fileManager.contentsOfDirectory(atPath: agentsDir)) ?? []
        return names.filter { name in
            isDirectory(agentsDir + "/" + name, fileManager: fileManager) && !name.hasPrefix(".")
        }.sorted()
    }

    static func isDirectory(_ path: String, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func absolute(_ path: String, cwd: String) -> String {
        if path.hasPrefix("/") { return path }
        if path.hasPrefix("~") { return NSString(string: path).expandingTildeInPath }
        return cwd + "/" + path
    }
}
