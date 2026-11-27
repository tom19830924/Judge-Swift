import Foundation

/// 讀 .env 檔。只支援 KEY=VALUE，# 開頭是註解，值可以用單引號或雙引號包起來。
public enum DotEnv {
    public static func parse(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst("export ".count)) }
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = line[line.startIndex..<separator].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            var value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2,
                let first = value.first, let last = value.last,
                first == last, first == "\"" || first == "'"
            {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        return values
    }

    /// 讀檔並寫進目前程序的環境變數。檔案不存在就當作沒有設定。
    @discardableResult
    public static func load(from path: String) -> [String: String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        let values = parse(text)
        for (key, value) in values { setenv(key, value, 1) }
        return values
    }
}
