import Foundation
import Foundry

/// 一項設定。secret 的值放代理人資料夾的 .env（key 就是環境變數名稱），其餘放 config.json。
/// setup 問用戶的時候也是照這份定義跑。
///
/// 選填的欄位也要登記：config.json 裡出現清單外的 key 會被當成打錯字報出來。
public struct SettingField: Sendable, Hashable {
    public var key: String
    public var label: String
    public var secret: Bool
    public var defaultValue: String?
    /// false 表示可以不寫，不寫時由使用的那一方決定行為
    public var required: Bool
    /// 給用戶的提示，例如去哪裡申請
    public var hint: String?

    public init(
        key: String, label: String, secret: Bool = false, defaultValue: String? = nil,
        required: Bool = true, hint: String? = nil,
    ) {
        self.key = key
        self.label = label
        self.secret = secret
        self.defaultValue = defaultValue
        self.required = required
        self.hint = hint
    }
}

/// 設定值：config.json 的 settings 保留原本的 JSON 型別，再合併 .env 的機密（一律是字串）。
/// 各服務商用 ``decode(_:owner:)`` 解成自己的結構，不要直接比對字串。
public typealias Settings = [String: JSONValue]

/// config.json 裡有清單外的 key。通常是打錯字，默默略過會讓人以為設定生效了。
public struct UnknownSettings: DescribedError {
    public var owner: String
    public var keys: [String]
    public var known: [String]

    public init(owner: String, keys: [String], known: [String]) {
        self.owner = owner
        self.keys = keys
        self.known = known
    }

    public var message: String {
        "\(owner) 不認得這些設定：\(keys.joined(separator: "、"))。認得的有：\(known.joined(separator: "、"))"
    }
}

/// 設定的值型別不對，例如該填 true / false 的地方填了字串
public struct InvalidSetting: DescribedError {
    public var owner: String
    public var key: String
    public var reason: String

    public init(owner: String, key: String, reason: String) {
        self.owner = owner
        self.key = key
        self.reason = reason
    }

    public var message: String { "\(owner) 的設定 \(key) 不對：\(reason)" }
}

/// 缺少設定時的錯誤。缺什麼一次講完，不要讓用戶試一次補一個。
public struct MissingSettings: DescribedError {
    public var owner: String
    public var labels: [String]

    public init(owner: String, labels: [String]) {
        self.owner = owner
        self.labels = labels
    }

    public var message: String {
        "\(owner) 缺少設定：\(labels.joined(separator: "、"))"
    }
}

extension [SettingField] {
    /// 把設定檔和 .env 的值合起來，對照欄位定義補預設值、檢查有沒有漏。
    /// - Parameters:
    ///   - stored: config.json 裡的設定
    ///   - secrets: .env 裡的機密
    ///   - owner: 錯誤訊息裡要顯示的名稱，例如「mixroute」
    /// - Returns: 必填欄位都有值的設定；選填欄位沒寫就不會出現
    /// - Throws: ``UnknownSettings`` 如果設定檔有清單外的 key；
    ///   ``MissingSettings`` 如果有必填欄位沒有值也沒有預設值
    public func resolve(stored: Settings, secrets: [String: String], owner: String) throws -> Settings {
        let known = Set(map(\.key))
        let unknown = stored.keys.filter { !known.contains($0) }.sorted()
        guard unknown.isEmpty else {
            throw UnknownSettings(owner: owner, keys: unknown, known: filter { !$0.secret }.map(\.key))
        }

        var settings: Settings = [:]
        var missing: [String] = []
        for field in self {
            // 機密只從 .env 拿：寫在 config.json 的一律不算，避免機密被提交進版控還能動
            let value: JSONValue? =
                field.secret
                ? secrets[field.key].map(JSONValue.string)
                : (stored[field.key] ?? field.defaultValue.map(JSONValue.string))
            // 空字串和 null 都等於沒寫
            if let value, value != .null, value != .string("") {
                settings[field.key] = value
            } else if field.required {
                missing.append(field.label)
            }
        }
        guard missing.isEmpty else { throw MissingSettings(owner: owner, labels: missing) }
        return settings
    }
}

extension Settings {
    /// 取出字串必填項（機密、網址這類）。resolve 過的設定不會缺，這裡只是把 optional 拆掉。
    /// - Throws: ``MissingSettings`` 如果這個 key 沒有值或不是字串
    public func require(_ key: String) throws -> String {
        guard case .string(let value) = self[key], !value.isEmpty else {
            throw MissingSettings(owner: "設定", labels: [key])
        }
        return value
    }

    /// 解成使用方自己的設定結構。型別不對時講出是哪個欄位，不要丟出看不懂的 DecodingError。
    /// - Parameters:
    ///   - type: 設定結構，欄位名稱就是 config.json 的 key
    ///   - owner: 錯誤訊息裡要顯示的名稱，例如「mixroute」
    /// - Returns: 解好的設定結構
    /// - Throws: ``MissingSettings`` 如果缺必填欄位；``InvalidSetting`` 如果型別或值不對
    public func decode<T: Decodable>(_ type: T.Type, owner: String) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: JSONEncoder().encode(self))
        } catch let error as DecodingError {
            throw Self.describe(error, owner: owner)
        }
    }

    static func describe(_ error: DecodingError, owner: String) -> any Error {
        switch error {
        case .keyNotFound(let key, _):
            return MissingSettings(owner: owner, labels: [key.stringValue])
        case .typeMismatch(let expected, let context):
            return InvalidSetting(
                owner: owner, key: key(context), reason: "要是\(typeName(expected))")
        case .valueNotFound(let expected, let context):
            return InvalidSetting(
                owner: owner, key: key(context), reason: "要是\(typeName(expected))")
        case .dataCorrupted(let context):
            return InvalidSetting(owner: owner, key: key(context), reason: context.debugDescription)
        @unknown default:
            return error
        }
    }

    private static func key(_ context: DecodingError.Context) -> String {
        context.codingPath.map(\.stringValue).joined(separator: ".")
    }

    private static func typeName(_ type: Any.Type) -> String {
        switch type {
        case is Bool.Type: return " true 或 false"
        case is String.Type: return "字串"
        case is Int.Type: return "整數"
        default: return " \(type)"
        }
    }
}

/// 一種模型 API 格式的定義：叫什麼、模型能帶哪些參數、怎麼建立用戶端。
/// 設定檔裡每個模型的 `api` 就是這裡的 `id`。
///
/// 依「格式」分而不是依「閘道」分：同一個閘道可以同時提供好幾種格式（mixroute 就是），
/// 而同一種格式也有很多家在提供（DeepSeek 也有 Anthropic 格式的端點）。
/// 新增一種格式＝寫一個這種定義，再登記到 ``Registry``，不用改組裝的程式。
public struct ModelAPI: Sendable {
    public var id: String
    public var displayName: String
    /// 模型可以帶的參數，全部選填。清單外的 key 會被當成打錯字報出來
    public var options: [SettingField]
    public var create: @Sendable (ModelEndpoint) throws -> any ModelClient

    public init(
        id: String, displayName: String, options: [SettingField],
        create: @escaping @Sendable (ModelEndpoint) throws -> any ModelClient,
    ) {
        self.id = id
        self.displayName = displayName
        self.options = options
        self.create = create
    }
}

/// 建一個模型用戶端需要的全部東西：哪個閘道、網址、身分證明、模型和它的參數
public struct ModelEndpoint: Sendable {
    /// 怎麼證明身分
    public enum Auth: Sendable {
        /// .env 裡的 key
        case apiKey(String)
        /// ChatGPT 帳號登入，token 由它提供
        case chatGPT(ChatGPTSession)
    }

    /// 設定檔的 provider id，用戶端要標在它產生的訊息上
    public var provider: String
    public var baseURL: String
    public var auth: Auth
    public var model: String
    /// 已經對照過 ``ModelAPI/options``，只剩認得的 key
    public var options: Settings

    public init(provider: String, baseURL: String, auth: Auth, model: String, options: Settings = [:]) {
        self.provider = provider
        self.baseURL = baseURL
        self.auth = auth
        self.model = model
        self.options = options
    }

    /// 用 key 的簡便寫法
    public init(provider: String, baseURL: String, apiKey: String, model: String, options: Settings = [:]) {
        self.init(provider: provider, baseURL: baseURL, auth: .apiKey(apiKey), model: model, options: options)
    }

    /// 只吃 key 的 API 用：ChatGPT 登入只對 OpenAI 的格式有用
    /// - Throws: ``InvalidSetting`` 如果這個 provider 是用 ChatGPT 登入
    public func apiKey() throws -> String {
        guard case .apiKey(let key) = auth else {
            throw InvalidSetting(
                owner: label, key: "auth", reason: "用 ChatGPT 登入的 provider 只能用 api 是 openai 的模型")
        }
        return key
    }

    /// 錯誤訊息裡怎麼稱呼這個模型
    public var label: String { "\(provider) / \(model)" }
}

/// 一個通訊軟體的定義。結構跟 ProviderDefinition 一樣。
public struct ChannelDefinition: Sendable {
    public var id: String
    public var displayName: String
    public var fields: [SettingField]
    public var create: @Sendable (Settings, Logger) throws -> any Channel

    public init(
        id: String, displayName: String, fields: [SettingField],
        create: @escaping @Sendable (Settings, Logger) throws -> any Channel,
    ) {
        self.id = id
        self.displayName = displayName
        self.fields = fields
        self.create = create
    }
}

/// 找不到指定 id 的服務商或通訊軟體
public struct UnknownComponent: DescribedError {
    public var kind: String
    public var id: String
    public var available: [String]

    public init(kind: String, id: String, available: [String]) {
        self.kind = kind
        self.id = id
        self.available = available
    }

    public var message: String {
        "不認識的\(kind)：\(id)。可用的有：\(available.joined(separator: "、"))"
    }
}
