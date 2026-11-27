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
