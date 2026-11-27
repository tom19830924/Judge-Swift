import Foundation

/// 輸出 log。格式是「[標籤] 內容」，方便在 log 裡追同一個來源。
/// 寫法可以替換：正式跑用 standard，測試用 silent 或自己收集起來。
public struct Logger: Sendable {
    public var write: @Sendable (String) -> Void

    public init(write: @escaping @Sendable (String) -> Void) {
        self.write = write
    }

    /// 印到 stdout。導到檔案時 stdout 會變成全緩衝，所以每行都 flush，不然看不到即時 log。
    public static let standard = Logger {
        print($0)
        fflush(stdout)
    }

    /// 什麼都不做
    public static let silent = Logger { _ in }

    public func log(_ message: String) {
        write(message)
    }

    /// 加上來源標籤，例如聊天室 ID
    public func log(tag: String, _ message: String) {
        write("[\(tag)] \(message)")
    }
}
