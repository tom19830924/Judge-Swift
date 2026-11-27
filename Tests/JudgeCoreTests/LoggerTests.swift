import JudgeCore
import Testing

@Suite("Logger")
struct LoggerTests {
    @Test("log 前面帶上聊天室 ID")
    func prefixesChatId() {
        let box = Box()
        Logger { box.add($0) }.log(chat: "793765384", "測試")
        #expect(box.lines == ["[793765384] 測試"])
    }

    @Test("沒有聊天室時原樣輸出")
    func plainLine() {
        let box = Box()
        Logger { box.add($0) }.log("啟動")
        #expect(box.lines == ["啟動"])
    }

    @Test("silent 什麼都不寫")
    func silentWritesNothing() {
        Logger.silent.log("不應該出現")
    }

    @Test("用量格式：輸入、快取讀寫、未快取、輸出、新")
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

/// 收集 log 的小盒子。測試是同步的，用 class 就夠。
final class Box: @unchecked Sendable {
    private(set) var lines: [String] = []
    func add(_ line: String) { lines.append(line) }
}
