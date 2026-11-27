import Foundation

extension String {
    /// 過長的文字保留頭尾，中間省略（以字元為單位，不會切壞中文）
    public func truncatedMiddle(max: Int = 30_000) -> String {
        let characters = Array(self)
        guard characters.count > max else { return self }
        let half = max / 2
        return """
            \(String(characters.prefix(half)))
            …（省略 \(characters.count - max) 字）…
            \(String(characters.suffix(half)))
            """
    }

    /// 超過上限就截斷並加省略號（以字元為單位）
    public func truncated(max: Int) -> String {
        let characters = Array(self)
        guard characters.count > max else { return self }
        return String(characters.prefix(max - 1)) + "…"
    }

    /// 左邊補空格到指定寬度，用來讓 log 的數字欄靠右對齊。超過寬度就原樣回傳。
    public func paddedLeft(to width: Int) -> String {
        let shortfall = width - count
        return shortfall > 0 ? String(repeating: " ", count: shortfall) + self : self
    }

    /// 右邊補空格到指定寬度，用來讓 log 的名稱欄靠左對齊。超過寬度就原樣回傳。
    public func paddedRight(to width: Int) -> String {
        let shortfall = width - count
        return shortfall > 0 ? self + String(repeating: " ", count: shortfall) : self
    }

    /// 切成每段最多 max 個字元，用來配合通訊軟體的長度上限
    public func chunked(max: Int) -> [String] {
        guard max > 0 else { return [self] }
        let characters = Array(self)
        guard characters.count > max else { return [self] }
        return stride(from: 0, to: characters.count, by: max).map { start in
            String(characters[start..<Swift.min(start + max, characters.count)])
        }
    }
}
