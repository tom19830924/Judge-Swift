import Foundation

/// 錯誤想自己決定怎麼顯示給用戶看，就實作這個。
/// 沒實作的錯誤會用 Swift 預設的字串表示。
public protocol DescribedError: Error {
    /// 給用戶看的一行說明
    var message: String { get }
}

/// 把任何錯誤轉成可讀的一行字
public func errorMessage(_ error: any Error) -> String {
    switch error {
    case let error as any DescribedError: return error.message
    case let error as URLError: return error.localizedDescription
    default: return "\(error)"
    }
}

/// 跟模型互動時的通用錯誤。各服務商把自己的錯誤碼翻成這些，呼叫端才不用認識服務商。
public enum ModelError: DescribedError {
    /// 對話超過模型的上下文上限，API 拒絕了
    case contextTooLong(detail: String)
    /// 服務商回了不符合預期的內容
    case invalidResponse(detail: String)

    public var message: String {
        switch self {
        case .contextTooLong(let detail): return "對話超過模型的上下文上限：\(detail)"
        case .invalidResponse(let detail): return "模型回應格式錯誤：\(detail)"
        }
    }
}
