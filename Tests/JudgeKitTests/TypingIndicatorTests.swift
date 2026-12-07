import Foundation
import TestSupport
import Testing

@testable import JudgeKit

@Suite("正在輸入中的提示")
struct TypingIndicatorTests {
    @Test("取消之前會定期重送")
    func repeatsUntilCancelled() async throws {
        let channel = FakeChannel()
        let typing = TypingIndicator(channel: channel, interval: .milliseconds(5)).start(chatID: "1")
        try await waitUntil { await channel.typingCount >= 3 }
        typing.cancel()
        await typing.value
    }

    @Test("取消之後就不再送")
    func stopsWhenCancelled() async throws {
        let channel = FakeChannel()
        let typing = TypingIndicator(channel: channel, interval: .milliseconds(5)).start(chatID: "1")
        try await waitUntil { await channel.typingCount >= 1 }
        typing.cancel()
        await typing.value

        let count = await channel.typingCount
        try await Task.sleep(for: .milliseconds(30))
        #expect(await channel.typingCount == count)
    }
}
