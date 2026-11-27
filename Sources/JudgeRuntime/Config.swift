import Foundation

/// 代理人資料夾的設定檔（config.json）。
/// 機密不放這裡，放同資料夾的 .env。
public struct Config: Codable, Sendable, Equatable {
    public struct Selection: Codable, Sendable, Equatable {
        public var id: String
        public var settings: [String: String]

        public init(id: String, settings: [String: String] = [:]) {
            self.id = id
            self.settings = settings
        }
    }

    public var provider: Selection
    public var channel: Selection

    public init(provider: Selection, channel: Selection) {
        self.provider = provider
        self.channel = channel
    }

    public static func load(from path: String) throws -> Config {
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw RuntimeError.message("讀不到設定檔 \(path)：\(error.localizedDescription)")
        }
        do {
            return try JSONDecoder().decode(Config.self, from: data)
        } catch {
            throw RuntimeError.message("設定檔格式錯誤 \(path)：\(error)")
        }
    }

    /// 取設定值，沒有就用預設值；兩者都沒有就報錯
    public func setting(_ keyPath: KeyPath<Config, Selection>, _ key: String, default fallback: String? = nil) throws -> String {
        let value = self[keyPath: keyPath].settings[key] ?? fallback
        guard let value, !value.isEmpty else {
            throw RuntimeError.message("設定檔缺少 \(self[keyPath: keyPath].id) 的 \(key)")
        }
        return value
    }
}

public enum RuntimeError: Error, CustomStringConvertible {
    case message(String)

    public var description: String {
        switch self {
        case .message(let text): return text
        }
    }
}
