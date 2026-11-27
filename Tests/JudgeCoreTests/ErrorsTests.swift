import Foundation
import Foundry
import Testing

@testable import JudgeCore

@Suite("模型錯誤")
struct ErrorsTests {
    @Test("上下文超長的說明帶上原始細節")
    func describesContextTooLong() {
        let error = ModelError.contextTooLong(detail: "prompt is too long")
        #expect(error.message.contains("上下文上限"))
        #expect(error.message.contains("prompt is too long"))
        #expect(errorMessage(error) == error.message)
    }

    @Test("回應格式錯誤的說明")
    func describesInvalidResponse() {
        #expect(ModelError.invalidResponse(detail: "缺 content").message.contains("缺 content"))
    }

    @Test("URLError 用系統的本地化說明")
    func describesURLError() {
        let error = URLError(.notConnectedToInternet)
        #expect(errorMessage(error) == error.localizedDescription)
    }
}

@Suite("用量文字")
struct UsageTextTests {
    @Test("輸入、快取讀寫、未快取、輸出、新")
    func formatsUsage() {
        let usage = Usage(
            inputTokens: 108_798, outputTokens: 229, cacheWriteTokens: 340, cacheReadTokens: 108_456)
        #expect(
            usageText(usage) == "用量：輸入 108798（快取讀 108456、寫 340、未快取 2），輸出 229，新 571")
    }

    @Test("完全沒命中快取時，新 = 輸入 + 輸出")
    func usageWithoutCache() {
        #expect(
            usageText(Usage(inputTokens: 100, outputTokens: 20))
                == "用量：輸入 100（快取讀 0、寫 0、未快取 100），輸出 20，新 120")
    }
}
