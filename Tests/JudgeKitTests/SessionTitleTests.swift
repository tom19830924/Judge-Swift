import Foundation
import JudgeKit
import Testing

@testable import JudgeKit

@Suite("對話標題")
struct SessionTitleTests {
    @Test("標題把換行和多餘空白壓成單一空格")
    func collapsesWhitespace() {
        #expect(SessionTitle.from("第一行\n  第二行") == "第一行 第二行")
        #expect(SessionTitle.from("   ") == "（沒有標題）")
    }

    @Test("太長的句子截短當標題")
    func truncatesLong() {
        let title = SessionTitle.from(String(repeating: "字", count: 100))
        #expect(title.count <= SessionTitle.maxLength)
        #expect(title.hasSuffix("…"))
    }

    @Test("逐字稿標出誰說的，略過沒有文字的訊息")
    func transcriptLabelsSpeakers() {
        let history: [Message] = [
            .user("幫我看一下程式"),
            Message(role: .assistant, content: [.toolCall(ToolCall(id: "c1", name: "read_file"))]),
            .toolResults([ToolResult(callID: "c1", content: "內容")]),
            .assistant("看完了"),
        ]
        #expect(SessionTitle.transcript(of: history) == "用戶：幫我看一下程式\n\n助理：看完了")
    }

    @Test("過長的逐字稿只留最後面")
    func transcriptKeepsTail() {
        let history: [Message] = [.user(String(repeating: "甲", count: 30_000)), .assistant("結尾")]
        let transcript = SessionTitle.transcript(of: history)
        #expect(transcript.hasPrefix("…（前面省略）"))
        #expect(transcript.hasSuffix("結尾"))
    }

    @Test("取名的請求不帶工具，也不帶原本的對話")
    func requestIsStandalone() {
        let request = SessionTitle.request(for: [.user("甲"), .assistant("乙")])
        #expect(request.tools.isEmpty)
        #expect(request.system == SessionTitle.instruction)
        #expect(request.messages.count == 1)
        #expect(request.messages[0].role == .user)
        #expect(request.messages[0].text.contains("用戶：甲"))
    }

    @Test("取名是一次性請求，不標快取")
    func requestSkipsCache() {
        #expect(!SessionTitle.request(for: [.user("甲")]).cachePrompt)
    }

    @Test("模型回覆去掉引號和句號，只留第一行")
    func cleansReply() {
        #expect(SessionTitle.cleaned("「重構計畫」。") == "重構計畫")
        #expect(SessionTitle.cleaned(" 重構計畫\n還有說明") == "重構計畫")
        #expect(SessionTitle.cleaned("\"Refactor plan\"") == "Refactor plan")
    }

    @Test("清完沒東西就回空字串，讓呼叫端決定怎麼辦")
    func cleansToEmpty() {
        #expect(SessionTitle.cleaned("「」") == "")
        #expect(SessionTitle.cleaned("") == "")
    }
}
