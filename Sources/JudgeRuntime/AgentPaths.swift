import Foundation

/// 代理人資料夾的位置。
/// judge 資料夾的決定順序：環境變數 JUDGE_HOME → 工作目錄的 judge.config.json 的 home → ~/.judge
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

    public static func resolveHome(
        cwd: String = FileManager.default.currentDirectoryPath,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default,
    ) -> String {
        if let home = environment["JUDGE_HOME"], !home.isEmpty {
            return absolute(home, cwd: cwd)
        }
        let projectConfig = cwd + "/judge.config.json"
        if let data = fileManager.contents(atPath: projectConfig),
            let object = try? JSONDecoder().decode([String: String].self, from: data),
            let home = object["home"], !home.isEmpty
        {
            return absolute(home, cwd: cwd)
        }
        return (environment["HOME"] ?? NSHomeDirectory()) + "/.judge"
    }

    /// 列出 judge 資料夾底下有哪些代理人，給錯誤訊息用
    public static func listAgents(home: String, fileManager: FileManager = .default) -> [String] {
        let agentsDir = home + "/agents"
        let names = (try? fileManager.contentsOfDirectory(atPath: agentsDir)) ?? []
        return names.filter { name in
            var isDirectory: ObjCBool = false
            let exists = fileManager.fileExists(atPath: agentsDir + "/" + name, isDirectory: &isDirectory)
            return exists && isDirectory.boolValue && !name.hasPrefix(".")
        }.sorted()
    }

    static func absolute(_ path: String, cwd: String) -> String {
        if path.hasPrefix("/") { return path }
        if path.hasPrefix("~") { return NSString(string: path).expandingTildeInPath }
        return cwd + "/" + path
    }
}
