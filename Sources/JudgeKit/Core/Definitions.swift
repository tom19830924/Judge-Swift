import Foundation
import Foundry

/// 一項設定。secret 的值放代理人資料夾的 .env（key 就是環境變數名稱），其餘放 config.json。
/// setup 問用戶的時候也是照這份定義跑。
public struct SettingField: Sendable, Hashable {
    public var key: String
    public var label: String
    public var secret: Bool
    public var defaultValue: String?
    /// 給用戶的提示，例如去哪裡申請
    public var hint: String?

    public init(
        key: String, label: String, secret: Bool = false, defaultValue: String? = nil,
        hint: String? = nil,
    ) {
        self.key = key
        self.label = label
        self.secret = secret
        self.defaultValue = defaultValue
        self.hint = hint
    }
}

/// 設定值：欄位 key 對到值。機密和非機密在這裡已經合併好。
public typealias Settings = [String: String]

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
    /// - Returns: 每個欄位都有值的完整設定
    /// - Throws: ``MissingSettings`` 如果有欄位沒有值也沒有預設值
    public func resolve(stored: Settings, secrets: Settings, owner: String) throws -> Settings {
        var settings: Settings = [:]
        var missing: [String] = []
        for field in self {
            let value = field.secret ? secrets[field.key] : (stored[field.key] ?? field.defaultValue)
            if let value, !value.isEmpty {
                settings[field.key] = value
            } else {
                missing.append(field.label)
            }
        }
        guard missing.isEmpty else { throw MissingSettings(owner: owner, labels: missing) }
        return settings
    }
}

extension Settings {
    /// 取出必填項。resolve 過的設定不會缺，這裡只是把 optional 拆掉。
    /// - Throws: ``MissingSettings`` 如果這個 key 沒有值
    public func require(_ key: String) throws -> String {
        guard let value = self[key], !value.isEmpty else {
            throw MissingSettings(owner: "設定", labels: [key])
        }
        return value
    }
}

/// 一個模型服務商的定義：叫什麼、需要哪些設定、怎麼建立用戶端。
/// 新增服務商＝寫一個這種定義，再登記到清單，不用改組裝的程式。
public struct ProviderDefinition: Sendable {
    public var id: String
    public var displayName: String
    public var fields: [SettingField]
    public var create: @Sendable (Settings) throws -> any ModelClient

    public init(
        id: String, displayName: String, fields: [SettingField],
        create: @escaping @Sendable (Settings) throws -> any ModelClient,
    ) {
        self.id = id
        self.displayName = displayName
        self.fields = fields
        self.create = create
    }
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
