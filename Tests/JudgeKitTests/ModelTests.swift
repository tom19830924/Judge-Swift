import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("用量文字")
struct UsageTextTests {
    @Test("輸入、快取讀寫、未快取、輸出、新")
    func formatsUsage() {
        let usage = Usage(
            inputTokens: 108_798, outputTokens: 229, cacheWriteTokens: 340, cacheReadTokens: 108_456)
        #expect(
            usage.summary == "用量：輸入 108798（快取讀 108456、寫 340、未快取 2），輸出 229，新 571")
    }

    @Test("完全沒命中快取時，新 = 輸入 + 輸出")
    func usageWithoutCache() {
        #expect(
            Usage(inputTokens: 100, outputTokens: 20).summary
                == "用量：輸入 100（快取讀 0、寫 0、未快取 100），輸出 20，新 120")
    }
}
