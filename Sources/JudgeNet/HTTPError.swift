import Foundation
import JudgeCore

public enum HTTPError: DescribedError, Sendable {
    /// 伺服器有回應，但狀態碼不是 2xx
    case status(code: Int, body: String)
    /// 連線層失敗（斷線、逾時、DNS 等）
    case transport(message: String)
    /// 回應不是預期的格式
    case decoding(message: String)

    public var message: String {
        switch self {
        case .status(let code, let body): return "HTTP \(code)：\(body)"
        case .transport(let message): return "連線失敗：\(message)"
        case .decoding(let message): return "回應格式錯誤：\(message)"
        }
    }
}

extension HTTPError: CustomStringConvertible {
    public var description: String { message }
}
