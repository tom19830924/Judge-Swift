import Foundation
import Foundry

/// 代理人資料夾的設定檔（config.json）。
/// 機密不放這裡，放同資料夾的 .env。
public struct Config: Codable, Sendable, Equatable {
    /// 選了哪個通訊軟體，以及它的非機密設定
    public struct Selection: Codable, Sendable, Equatable {
        public var id: String
        public var settings: Settings

        public init(id: String, settings: Settings = [:]) {
            self.id = id
            self.settings = settings
        }
    }

    /// 一個模型閘道：一組網址加一種身分證明，底下列出可以用的模型。
    ///
    /// 身分證明預設是 key，照 `id` 去 .env 找（見 ``ModelCatalog/keyName(for:)``）；
    /// `auth` 是 `chatgpt` 時改用 ChatGPT 帳號登入（`judge login`），不用 key，網址也可以省略。
    public struct Provider: Codable, Sendable, Equatable {
        /// provider 的名稱，要唯一。訊息記錄「是誰產生的」用的就是它
        public var id: String
        /// 用 key 的 provider 一定要寫；用 ChatGPT 登入的可以省略，用內建的網址
        public var baseURL: String?
        /// nil 是用 key；目前只認得 `chatgpt`
        public var auth: String?
        public var models: [ModelEntry]

        /// ChatGPT 帳號登入
        public static let chatGPTAuth = "chatgpt"

        public init(id: String, baseURL: String? = nil, auth: String? = nil, models: [ModelEntry]) {
            self.id = id
            self.baseURL = baseURL
            self.auth = auth
            self.models = models
        }

        /// 要用 ChatGPT 帳號登入的 provider
        public var usesChatGPTLogin: Bool { auth == Self.chatGPTAuth }
    }

    /// 一個可以用的模型：名稱、走哪種 API 格式，其餘欄位都是這個模型的參數
    /// （`thinking`、`effort`…，各 API 能填的不同，由 ``ModelAPI`` 檢查）。
    ///
    /// `api` 每個模型都要明寫，不從模型名稱推：同一個模型在不同閘道名稱不同，
    /// 同一個模型也可能有好幾種端點，名稱靠不住（pi 也是每個模型明寫）。
    public struct ModelEntry: Codable, Sendable, Equatable {
        public var model: String
        public var api: String
        public var options: Settings

        public init(model: String, api: String, options: Settings = [:]) {
            self.model = model
            self.api = api
            self.options = options
        }

        /// 參數跟 `model`、`api` 寫在同一層，所以整個物件先讀成 JSON 再拆
        public init(from decoder: any Decoder) throws {
            var fields = try Settings(from: decoder)
            guard case .string(let model) = fields.removeValue(forKey: "model"), !model.isEmpty else {
                throw RuntimeError.message("模型設定少了 model（模型名稱）")
            }
            guard case .string(let api) = fields.removeValue(forKey: "api"), !api.isEmpty else {
                throw RuntimeError.message("模型 \(model) 少了 api（anthropic、openai、gemini 其中一種）")
            }
            self.init(model: model, api: api, options: fields)
        }

        public func encode(to encoder: any Encoder) throws {
            var fields = options
            fields["model"] = .string(model)
            fields["api"] = .string(api)
            try fields.encode(to: encoder)
        }
    }

    public var providers: [Provider]
    public var channel: Selection
    /// 一則訊息最多做幾輪推論。沒寫就用 ``defaultMaxSteps``。
    public var maxSteps: Int?

    /// 一則訊息預設最多做幾輪推論。夠做完一件多步驟的工作，又不會無限跑下去。
    public static let defaultMaxSteps = 30

    public init(providers: [Provider], channel: Selection, maxSteps: Int? = nil) {
        self.providers = providers
        self.channel = channel
        self.maxSteps = maxSteps
    }

    /// 實際要用的步數上限
    public var steps: Int { maxSteps ?? Self.defaultMaxSteps }

    public static func load(from path: String) throws -> Config {
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw RuntimeError.message("讀不到設定檔 \(path)：\(error.localizedDescription)")
        }
        let config: Config
        do {
            config = try JSONDecoder().decode(Config.self, from: data)
        } catch {
            // 舊版只有一個 provider。直接講怎麼改，不要丟一串解碼錯誤讓人猜
            if let old = try? JSONDecoder().decode([String: JSONValue].self, from: data),
                old["provider"] != nil, old["providers"] == nil
            {
                throw RuntimeError.message(
                    "設定檔 \(path) 是舊格式：provider 改成 providers 陣列，"
                        + "每個 provider 有 id、baseURL、models，每個模型寫 model 和 api。格式見 docs/schema.md")
            }
            throw RuntimeError.message("設定檔格式錯誤 \(path)：\(error)")
        }
        // 填了不合理的值就直接講，不要默默用預設值讓人以為有生效
        if let maxSteps = config.maxSteps, maxSteps <= 0 {
            throw RuntimeError.message("設定檔 \(path) 的 maxSteps 必須是正整數")
        }
        if let problem = config.providersProblem {
            throw RuntimeError.message("設定檔 \(path) 的 providers 不對：\(problem)")
        }
        return config
    }

    /// providers 的結構問題，沒問題回 nil。
    /// 第一個 provider 的第一個模型是預設，所以至少要有一個；id 要唯一，訊息才分得出是誰產生的。
    var providersProblem: String? {
        guard !providers.isEmpty else { return "至少要有一個 provider" }
        var seen: Set<String> = []
        for provider in providers {
            guard !provider.id.isEmpty else { return "有 provider 沒有 id" }
            guard seen.insert(provider.id).inserted else { return "id 重複：\(provider.id)" }
            guard !provider.models.isEmpty else { return "\(provider.id) 至少要列一個模型" }
            if let auth = provider.auth, auth != Provider.chatGPTAuth {
                return "\(provider.id) 的 auth 只能填 \(Provider.chatGPTAuth)，現在是「\(auth)」"
            }
            if provider.auth == nil, provider.baseURL?.isEmpty ?? true {
                return "\(provider.id) 少了 baseURL（用 key 的 provider 一定要寫網址）"
            }
        }
        return nil
    }

    /// 寫成人看得懂的樣子：有縮排、欄位照字母排、網址的 `/` 不寫成 `\/`（這個檔案會有人打開來讀、手動改）
    public func save(to path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        try (data + Data("\n".utf8)).write(to: URL(fileURLWithPath: path))
    }
}

public enum RuntimeError: DescribedError {
    case message(String)

    public var message: String {
        switch self {
        case .message(let text): return text
        }
    }
}
