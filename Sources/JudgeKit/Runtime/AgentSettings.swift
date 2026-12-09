import Foundation
import Foundry

/// 程式跑起來之後改設定用：`/models` 換模型時讀寫 config.json、建出新的用戶端。
///
/// 機密（.env）只在啟動時讀一次：之後在 .env 加了新的 key，要重啟才讀得到。
public struct AgentSettings: Sendable {
    let configPath: String
    let secrets: [String: String]
    /// ChatGPT 登入的 token 檔放在哪個資料夾（代理人資料夾）
    let authDirectory: String
    /// 還沒登入時要告訴用戶打的指令，參數是 provider id
    let loginCommand: @Sendable (String) -> String
    /// 問服務商有哪些模型。正式是打 `/v1/models`，測試換成假的
    let fetchModels: @Sendable (_ baseURL: String, _ key: String) async throws -> [String]

    public init(
        configPath: String, secrets: [String: String], authDirectory: String,
        loginCommand: @escaping @Sendable (String) -> String,
    ) {
        self.init(
            configPath: configPath, secrets: secrets, authDirectory: authDirectory,
            loginCommand: loginCommand,
            fetchModels: { try await AgentSetup.listModels(baseURL: $0, key: $1) })
    }

    init(
        configPath: String, secrets: [String: String], authDirectory: String,
        loginCommand: @escaping @Sendable (String) -> String,
        fetchModels: @escaping @Sendable (_ baseURL: String, _ key: String) async throws -> [String],
    ) {
        self.configPath = configPath
        self.secrets = secrets
        self.authDirectory = authDirectory
        self.loginCommand = loginCommand
        self.fetchModels = fetchModels
    }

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
}
