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

    /// 截成適合寫進 log 的一行：只取第一行，再截到指定寬度。
    /// 被截掉的部分（不管是換行還是超長）都以省略號結尾，看得出後面還有東西。
    public func firstLine(max: Int) -> String {
        let line = prefix { !$0.isNewline }
        let truncated = String(line).truncated(max: max)
        // 原文有換行而且第一行沒被截過，省略號要自己補
        if line.count < count && truncated.count == line.count { return truncated + "…" }
        return truncated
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

    /// 指令列裡「單純的一個詞」：不是選項、也不是引號字串的碎片。
    /// 用來從指令中挑出子命令和檔名。
    public var isBareWord: Bool {
        guard let first else { return false }
        return first != "-" && !contains("\"") && !contains("'") && !contains("$")
    }

    /// 看起來像檔案或路徑：含斜線，或含點而且點不在開頭（排除 `.` 和 `..`）
    public var looksLikePath: Bool {
        if contains("/") { return true }
        guard let index = firstIndex(of: "."), index != startIndex else { return false }
        return true
    }

    /// 路徑的最後一段，也就是檔名。結尾的斜線會先去掉。
    public var lastPathSegment: String {
        let trimmed = hasSuffix("/") ? String(dropLast()) : self
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }
}
