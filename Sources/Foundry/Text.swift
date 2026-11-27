import Foundation

/// 過長的文字保留頭尾，中間省略（以字元為單位，不會切壞中文）
public func truncate(_ text: String, max: Int = 30_000) -> String {
    let characters = Array(text)
    guard characters.count > max else { return text }
    let half = max / 2
    let head = String(characters.prefix(half))
    let tail = String(characters.suffix(half))
    return "\(head)\n…（省略 \(characters.count - max) 字）…\n\(tail)"
}

/// 超過上限就截斷並加省略號（以字元為單位）
public func truncateTail(_ text: String, max: Int) -> String {
    let characters = Array(text)
    guard characters.count > max else { return text }
    return String(characters.prefix(max - 1)) + "…"
}

/// 把文字切成每段最多 max 個字元，用來配合通訊軟體的長度上限
public func chunked(_ text: String, max: Int) -> [String] {
    guard max > 0 else { return [text] }
    let characters = Array(text)
    guard characters.count > max else { return [text] }
    return stride(from: 0, to: characters.count, by: max).map { start in
        String(characters[start..<min(start + max, characters.count)])
    }
}
