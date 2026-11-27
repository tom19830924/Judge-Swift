import Foundation
import Foundry
import JudgeCore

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
