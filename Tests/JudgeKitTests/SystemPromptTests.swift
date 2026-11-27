import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("system prompt")
struct SystemPromptTests {
    @Test("身分放在最前面，後面接通用規則")
    func putsIdentityFirst() {
        let prompt = SystemPrompt(identity: "  你是 judge-dev  ", channelName: "Telegram").text
        #expect(prompt.hasPrefix("你是 judge-dev\n\n## 回覆"))
        #expect(prompt.contains("用戶透過 Telegram 跟你對話"))
    }

    @Test("沒有身分時不會留下空白段落")
    func handlesEmptyIdentity() {
        #expect(SystemPrompt(identity: "   \n", channelName: "Telegram").text.hasPrefix("## 回覆"))
    }

    @Test("讀不到 IDENTITY.md 就當作空的")
    func missingIdentityFile() {
        let prompt = SystemPrompt(
            identityPath: "/tmp/no-such-identity-\(UUID().uuidString).md", channelName: "Telegram")
        #expect(prompt.identity.isEmpty)
    }

    @Test("讀得到 IDENTITY.md 時內容會進 prompt")
    func readsIdentityFile() throws {
        let path = NSTemporaryDirectory() + "identity-\(UUID().uuidString).md"
        try "你是測試代理人".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(SystemPrompt(identityPath: path, channelName: "Telegram").text.hasPrefix("你是測試代理人"))
    }
}
