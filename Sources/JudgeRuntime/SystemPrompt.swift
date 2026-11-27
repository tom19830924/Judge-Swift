import Foundation

/// 組出 system prompt：代理人的身分（IDENTITY.md）在最前面，接著是程式通用的規則。
/// 身分和專屬規則放在代理人資料夾，這裡只放跟哪個代理人無關的。
public func buildSystemPrompt(identity: String, channelName: String) -> String {
    var sections: [String] = []
    let identity = identity.trimmingCharacters(in: .whitespacesAndNewlines)
    if !identity.isEmpty { sections.append(identity) }
    sections.append(
        """
        ## 回覆
        - 用戶透過 \(channelName) 跟你對話。
        - 一律用繁體中文，簡潔直接。訊息會顯示在手機上，避免冗長的說明。
        - 回覆以純文字顯示，不會套用 Markdown：不要用 **粗體**、# 標題、表格、`反引號`、[文字](連結)，符號會原樣出現。
          - 要分段就空一行；小標題單獨一行即可。
          - 清單用「•」或「1.」開頭。
        """)
    return sections.joined(separator: "\n\n")
}

/// 讀代理人的 IDENTITY.md，沒有就回空字串
public func readIdentity(at path: String) -> String {
    (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}
