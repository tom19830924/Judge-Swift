import Foundation
import Testing

@testable import JudgeRuntime

@Suite("DotEnv")
struct DotEnvTests {
    @Test("基本的 KEY=VALUE")
    func parsesPairs() {
        let values = DotEnv.parse("A=1\nB=hello")
        #expect(values == ["A": "1", "B": "hello"])
    }

    @Test("忽略空行和註解")
    func skipsCommentsAndBlanks() {
        #expect(DotEnv.parse("\n# comment\nA=1\n  \n") == ["A": "1"])
    }

    @Test("去掉包住值的引號")
    func stripsQuotes() {
        #expect(DotEnv.parse(#"A="x y""#) == ["A": "x y"])
        #expect(DotEnv.parse("A='x y'") == ["A": "x y"])
    }

    @Test("支援 export 前綴，兩側空白會去掉")
    func handlesExportAndSpaces() {
        #expect(DotEnv.parse("export  A = 1 ") == ["A": "1"])
    }

    @Test("值裡面有等號不會被切斷")
    func keepsEqualsInValue() {
        #expect(DotEnv.parse("A=a=b=c") == ["A": "a=b=c"])
    }

    @Test("沒有等號或沒有 key 的行跳過")
    func skipsMalformed() {
        #expect(DotEnv.parse("nonsense\n=1\nA=2") == ["A": "2"])
    }

    @Test("檔案不存在時回空的，不會當掉")
    func missingFile() {
        #expect(DotEnv.load(from: "/tmp/definitely-not-here-\(UUID().uuidString)").isEmpty)
    }
}

@Suite("system prompt")
struct SystemPromptTests {
    @Test("身分放在最前面，後面接通用規則")
    func putsIdentityFirst() {
        let prompt = buildSystemPrompt(identity: "  你是 judge-dev  ", channelName: "Telegram")
        #expect(prompt.hasPrefix("你是 judge-dev\n\n## 回覆"))
        #expect(prompt.contains("用戶透過 Telegram 跟你對話"))
    }

    @Test("沒有身分時不會留下空白段落")
    func handlesEmptyIdentity() {
        let prompt = buildSystemPrompt(identity: "   \n", channelName: "Telegram")
        #expect(prompt.hasPrefix("## 回覆"))
    }

    @Test("讀不到 IDENTITY.md 就當作空的")
    func missingIdentityFile() {
        #expect(readIdentity(at: "/tmp/no-such-identity-\(UUID().uuidString).md") == "")
    }
}
