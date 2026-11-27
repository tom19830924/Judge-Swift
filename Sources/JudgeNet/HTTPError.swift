import Foundation

public enum HTTPError: Error, Sendable {
    /// 伺服器有回應，但狀態碼不是 2xx
    case status(code: Int, body: String)
    /// 連線層失敗（斷線、逾時、DNS 等）
    case transport(message: String)
    /// 回應不是預期的格式
    case decoding(message: String)
}

extension HTTPError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .status(let code, let body): return "HTTP \(code)：\(body)"
        case .transport(let message): return "連線失敗：\(message)"
        case .decoding(let message): return "回應格式錯誤：\(message)"
        }
    }
}

/// 把任何錯誤轉成可讀的一行字
public func errorMessage(_ error: any Error) -> String {
    switch error {
    case let error as HTTPError: return error.description
    case let error as URLError: return error.localizedDescription
    // 自訂錯誤多半有 CustomStringConvertible，插值就會用它的 description
    default: return "\(error)"
    }
}
