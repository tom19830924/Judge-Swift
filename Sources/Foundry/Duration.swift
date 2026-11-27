import Foundation

extension Duration {
    /// 給人看的秒數，例如 `2.4s`。log 要垂直對齊，所以固定一位小數。
    public var secondsText: String {
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        return String(format: "%.1fs", seconds)
    }
}
