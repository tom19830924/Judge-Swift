import Foundation
import Foundry

/// 代理人資料夾的設定檔（config.json）。
/// 機密不放這裡，放同資料夾的 .env。
public struct Config: Codable, Sendable, Equatable {
    /// 選了哪個服務商 / 通訊軟體，以及它的非機密設定
    public struct Selection: Codable, Sendable, Equatable {
        public var id: String
        public var settings: Settings

        public init(id: String, settings: Settings = [:]) {
            self.id = id
            self.settings = settings
        }
    }

    public var provider: Selection
    public var channel: Selection
    /// 一則訊息最多做幾輪推論。沒寫就用 ``defaultMaxSteps``。
    public var maxSteps: Int?

    /// 一則訊息預設最多做幾輪推論。夠做完一件多步驟的工作，又不會無限跑下去。
    public static let defaultMaxSteps = 30

    public init(provider: Selection, channel: Selection, maxSteps: Int? = nil) {
        self.provider = provider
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
            throw RuntimeError.message("設定檔格式錯誤 \(path)：\(error)")
        }
        // 填了不合理的值就直接講，不要默默用預設值讓人以為有生效
        if let maxSteps = config.maxSteps, maxSteps <= 0 {
            throw RuntimeError.message("設定檔 \(path) 的 maxSteps 必須是正整數")
        }
        return config
    }

    public func save(to path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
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
