import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

@Suite("通訊軟體協定")
struct ChannelTests {
    /// 只實作必要方法的通訊軟體，用來驗證協定的預設實作
    struct MinimalChannel: Channel {
        func start(onMessage: @escaping @Sendable (IncomingMessage) async -> Void) async throws {}
        func send(chatID: String, text: String, buttons: [ChoiceButton]) async throws {}
    }

    @Test("指令的 slashed 補上用戶實際要打的斜線")
    func commandSlashed() {
        #expect(Command(name: "new", description: "開新的對話").slashed == "/new")
    }

    @Test("不支援選單的通訊軟體呼叫註冊不會出錯")
    func setCommandsHasDefaultImplementation() async throws {
        // 預設是空實作，新增通訊軟體時不必為了編譯而寫一個用不到的方法
        try await MinimalChannel().setCommands([Command(name: "new", description: "開新的對話")])
    }

    @Test("不支援輸入中提示的通訊軟體呼叫也不會出錯")
    func typingHasDefaultImplementation() async throws {
        try await MinimalChannel().typing(chatID: "1")
    }

    @Test("不帶按鈕的簡便寫法等同送出空按鈕")
    func sendWithoutButtons() async throws {
        let channel = FakeChannel()
        try await channel.send(chatID: "1", text: "你好")
        #expect(await channel.sentButtons == [[]])
    }
}
