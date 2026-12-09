import Foundation
import Foundry

/// 程式跑起來之後改設定用：`/models` 換模型、`/providers` 新增服務商時讀寫 config.json 和 .env、
/// 建出新的用戶端。
///
/// 設定檔和機密每次都重讀，新增服務商寫進 .env 的 key 馬上就讀得到。
public struct AgentSettings: Sendable {
    let configPath: String
    let envPath: String
    /// ChatGPT 登入的 token 檔放在哪個資料夾（代理人資料夾）
    let authDirectory: String
    /// 還沒登入時要告訴用戶打的指令，參數是 provider id
    let loginCommand: @Sendable (String) -> String
    /// 問服務商有哪些模型。正式是打 `/v1/models`，測試換成假的
    let fetchModels: @Sendable (_ baseURL: String, _ key: String) async throws -> [String]

    public init(
        configPath: String, envPath: String, authDirectory: String,
        loginCommand: @escaping @Sendable (String) -> String,
    ) {
        self.init(
            configPath: configPath, envPath: envPath, authDirectory: authDirectory,
            loginCommand: loginCommand,
            fetchModels: { try await AgentSetup.listModels(baseURL: $0, key: $1) })
    }

    init(
        configPath: String, envPath: String, authDirectory: String,
        loginCommand: @escaping @Sendable (String) -> String,
        fetchModels: @escaping @Sendable (_ baseURL: String, _ key: String) async throws -> [String],
    ) {
        self.configPath = configPath
        self.envPath = envPath
        self.authDirectory = authDirectory
        self.loginCommand = loginCommand
        self.fetchModels = fetchModels
    }

    /// .env 的內容，每次都重讀
    var secrets: [String: String] { DotEnv.load(from: envPath) }

    /// 設定檔裡的這家服務商。每次都重讀，拿到的是最新的
    func provider(_ id: String) throws -> Config.Provider {
        guard let provider = try Config.load(from: configPath).providers.first(where: { $0.id == id }) else {
            throw RuntimeError.message("設定檔裡沒有 \(id) 這家服務商")
        }
        return provider
    }

    /// 問這家服務商有哪些模型（OpenAI 格式的 `GET /v1/models`）
    func listModels(for provider: Config.Provider) async throws -> [String] {
        guard !provider.usesChatGPTLogin, let baseURL = provider.baseURL else {
            throw RuntimeError.message("\(provider.id) 用 ChatGPT 帳號登入，沒辦法列出模型")
        }
        let keyName = ModelCatalog.keyName(for: provider.id)
        guard let key = secrets[keyName], !key.isEmpty else {
            throw RuntimeError.message(".env 裡沒有 \(keyName)")
        }
        return try await fetchModels(baseURL, key)
    }

    /// 把這家服務商換成新的模型：先建出用戶端（設定不對就在這裡報錯，不會寫壞設定檔），再存回 config.json
    func apply(_ entry: Config.ModelEntry, to providerID: String) throws -> ModelOption {
        var config = try Config.load(from: configPath)
        guard let index = config.providers.firstIndex(where: { $0.id == providerID }) else {
            throw RuntimeError.message("設定檔裡沒有 \(providerID) 這家服務商")
        }
        config.providers[index].model = entry
        let catalog = try ModelCatalog.build(
            providers: [config.providers[index]], secrets: secrets, authDirectory: authDirectory,
            loginCommand: loginCommand)
        try config.save(to: configPath)
        return catalog.defaultOption
    }

    /// 新增一家服務商：key 寫進 .env、服務商加到設定檔最後面，回傳建好的用戶端。
    /// id 跟現有的重複時在後面加數字（`mixroute2`），key 的名稱跟著 id 走
    func addProvider(_ result: InitResult) throws -> ModelOption {
        var config = try Config.load(from: configPath)
        var provider = result.provider
        let taken = Set(config.providers.map(\.id))
        var number = 2
        while taken.contains(provider.id) {
            provider.id = result.provider.id + String(number)
            number += 1
        }
        try Self.writeSecret(name: ModelCatalog.keyName(for: provider.id), value: result.key, to: envPath)
        let catalog = try ModelCatalog.build(
            providers: [provider], secrets: secrets, authDirectory: authDirectory, loginCommand: loginCommand)
        config.providers.append(provider)
        try config.save(to: configPath)
        return catalog.defaultOption
    }

    /// 在 .env 寫入一個機密：原本的內容留著，同名的換掉。檔案只有自己讀得到
    static func writeSecret(name: String, value: String, to path: String) throws {
        let existing = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        var lines = existing.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        lines.removeAll { $0.hasPrefix(name + "=") }
        lines.append("\(name)=\(value)")
        let content = Data((lines.joined(separator: "\n") + "\n").utf8)
        guard
            FileManager.default.createFile(
                atPath: path, contents: content, attributes: [.posixPermissions: 0o600])
        else { throw RuntimeError.message("寫不進 \(path)") }
    }
}
