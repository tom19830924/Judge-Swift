import Foundation
import Foundry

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
