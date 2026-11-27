import Foundation

/// 代理人的身分和規則，組成送給模型的 system prompt。
/// 身分放在最前面，接著是程式通用的規則；專屬規則放代理人資料夾，這裡只放跟哪個代理人無關的。
public struct SystemPrompt: Sendable {
    /// IDENTITY.md 的內容
    public var identity: String
    /// 用戶是透過哪個通訊軟體講話，影響回覆的排版建議
    public var channelName: String

    public init(identity: String, channelName: String) {
        self.identity = identity
        self.channelName = channelName
    }

    /// 讀代理人資料夾的 IDENTITY.md，檔案不存在就當作沒有身分
    public init(identityPath: String, channelName: String) {
        self.init(
            identity: (try? String(contentsOfFile: identityPath, encoding: .utf8)) ?? "",
            channelName: channelName,
        )
    }

    public var text: String {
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
}
