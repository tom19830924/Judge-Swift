import Foundation
import Foundry
import OpenAIKit

/// 設定檔裡的一個服務商和它現在用的模型，已經建好用戶端
public struct ModelOption: Sendable {
    public var client: any ModelClient
    /// 設定檔裡的 api（anthropic、openai…）
    public var api: String

    public init(client: any ModelClient, api: String) {
        self.client = client
        self.api = api
    }

    public var provider: String { client.provider }
    public var model: String { client.model }
    /// 給人看的名稱，切換清單的按鈕和 `/status` 用
    public var label: String { "\(provider) / \(model)" }
}

/// 設定檔裡所有的服務商，每個一個選項（服務商加上它現在用的模型）。第一次用的時候用第一個。
///
/// 啟動時就把每個用戶端都建好：設定寫錯（少 key、參數打錯字、api 不認得）
/// 在啟動時就報出來，不要等到用戶切過去才失敗。
public struct ModelCatalog: Sendable {
    /// 至少有一個
    public let options: [ModelOption]
    /// 這些模型用到的 key 名稱，啟動時要從子程序的環境拿掉
    public let secretKeys: [String]
    /// 用 ChatGPT 登入、但還沒登入過的 provider。啟動時提醒用戶
    public let loginRequired: [String]

    /// - Parameters:
    ///   - options: 至少要有一個，第一個是預設
    ///   - secretKeys: 這些模型用到的 key 名稱
    ///   - loginRequired: 還沒登入的 provider
    public init(options: [ModelOption], secretKeys: [String] = [], loginRequired: [String] = []) {
        precondition(!options.isEmpty, "至少要有一個模型")
        self.options = options
        self.secretKeys = secretKeys
        self.loginRequired = loginRequired
    }

    /// 只有一個模型的清單（測試和單一模型的場合用）
    public init(single client: any ModelClient) {
        self.init(options: [ModelOption(client: client, api: "")])
    }

    public var defaultOption: ModelOption { options[0] }

    /// 照設定檔建出每個服務商的用戶端。
    /// - Parameters:
    ///   - providers: 設定檔的 providers
    ///   - secrets: .env 的內容
    ///   - authDirectory: ChatGPT 登入的 token 檔放在哪個資料夾（代理人資料夾）
    ///   - loginCommand: 還沒登入時要告訴用戶打的指令，參數是 provider id
    /// - Returns: 照設定檔順序排好的清單，一個服務商一個
    /// - Throws: 少 key（``MissingSettings``）、api 不認得或還不支援、參數不對
    public static func build(
        providers: [Config.Provider], secrets: [String: String], authDirectory: String? = nil,
        loginCommand: (String) -> String = { "judge login <代理人> --provider \($0)" },
    ) throws -> ModelCatalog {
        var options: [ModelOption] = []
        var keys: [String] = []
        var loginRequired: [String] = []
        for provider in providers {
            let auth: ModelEndpoint.Auth
            if provider.usesChatGPTLogin {
                guard let authDirectory else {
                    throw RuntimeError.message("\(provider.id) 用 ChatGPT 登入，但不知道 token 檔要放哪裡")
                }
                let path = tokenPath(for: provider.id, in: authDirectory)
                // 還沒登入不擋啟動：其他模型照樣能用，等真的用到才報錯
                if !FileManager.default.fileExists(atPath: path) { loginRequired.append(provider.id) }
                auth = .chatGPT(ChatGPTSession(path: path, loginCommand: loginCommand(provider.id)))
            } else {
                let keyName = keyName(for: provider.id)
                keys.append(keyName)
                guard let apiKey = secrets[keyName], !apiKey.isEmpty else {
                    throw MissingSettings(owner: provider.id, labels: ["\(keyName)（寫在 .env）"])
                }
                auth = .apiKey(apiKey)
            }
            let baseURL = provider.baseURL ?? (provider.usesChatGPTLogin ? OpenAIClient.chatGPTBaseURL : "")
            let entry = provider.model
            let api = try Registry.api(id: entry.api)
            let endpoint = ModelEndpoint(
                provider: provider.id, baseURL: baseURL, auth: auth, model: entry.model,
                options: try api.options.resolve(
                    stored: entry.options, secrets: [:], owner: "\(provider.id) / \(entry.model)"))
            options.append(ModelOption(client: try api.create(endpoint), api: entry.api))
        }
        guard !options.isEmpty else { throw RuntimeError.message("設定檔裡沒有任何模型") }
        return ModelCatalog(options: options, secretKeys: keys, loginRequired: loginRequired)
    }

    /// 用 ChatGPT 登入的 provider，token 檔放在代理人資料夾的 `<provider id>.auth.json`
    public static func tokenPath(for providerID: String, in directory: String) -> String {
        "\(directory)/\(providerID).auth.json"
    }

    /// provider 的 key 在 .env 裡的名稱：id 轉大寫、非英數換成底線，再接 `_API_KEY`。
    /// 例如 `mixroute` → `MIXROUTE_API_KEY`。
    public static func keyName(for providerID: String) -> String {
        let name = providerID.uppercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" }
        return String(name) + "_API_KEY"
    }
}

/// 每個聊天室目前用哪個服務商。不寫進設定檔，從對話紀錄推回來：
///
/// - 冷啟動接回對話、`/resume` 切回舊對話：用那段對話最後一則模型回覆的服務商（``follow(_:chatID:)``）
/// - `/new`：沿用現在的
/// - 第一次用（還沒有任何回覆）、或那家服務商已經從設定檔拿掉：用第一個
///
/// 已知的取捨：切換了但還沒聊就重啟，會回到原本那家（db 裡最後一則回覆還是它的）。
public actor ModelSelection {
    /// `/models` 換了某家的模型就換掉它的用戶端（``replace(_:)``），所以不是建好就固定
    public private(set) var catalog: ModelCatalog
    private var chosen: [String: Int] = [:]

    public init(catalog: ModelCatalog) {
        self.catalog = catalog
    }

    /// 這個聊天室目前用的模型在清單裡的位置
    public func index(chatID: String) -> Int {
        chosen[chatID] ?? 0
    }

    public func current(chatID: String) -> ModelOption {
        catalog.options[index(chatID: chatID)]
    }

    /// 換掉這個聊天室的服務商。位置不在清單裡就回 false，什麼都不改
    @discardableResult
    public func select(_ index: Int, chatID: String) -> Bool {
        guard catalog.options.indices.contains(index) else { return false }
        chosen[chatID] = index
        return true
    }

    /// 換掉某家服務商的用戶端（`/models` 換了它的模型）。清單裡沒有這家就什麼都不改。
    /// 每個聊天室選的是第幾家，位置不變，所以正在用這家的聊天室下一輪就會用新的模型
    public func replace(_ option: ModelOption) {
        var options = catalog.options
        guard let index = options.firstIndex(where: { $0.provider == option.provider }) else { return }
        options[index] = option
        catalog = ModelCatalog(
            options: options, secretKeys: catalog.secretKeys, loginRequired: catalog.loginRequired)
    }

    /// 加一家服務商（`/providers` 新增的），排在最後面。原本每個聊天室選的位置不受影響
    public func add(_ option: ModelOption) {
        catalog = ModelCatalog(
            options: catalog.options + [option], secretKeys: catalog.secretKeys,
            loginRequired: catalog.loginRequired)
    }

    /// 這個聊天室換到某家服務商。清單裡沒有就什麼都不改
    public func select(provider: String, chatID: String) {
        guard let index = catalog.options.firstIndex(where: { $0.provider == provider }) else { return }
        chosen[chatID] = index
    }

    /// 照這段對話最後一則模型回覆的服務商切過去。沒有回覆、或那家已經不在設定檔裡，就用第一個
    public func follow(_ history: [Message], chatID: String) {
        let provider = history.last { $0.role == .assistant && $0.provider != nil }?.provider
        chosen[chatID] = catalog.options.firstIndex { $0.provider == provider } ?? 0
    }
}
