import Foundation
import Foundry
import Testing

@Suite("Logger")
struct LoggerTests {
    @Test("log 前面帶上來源標籤")
    func prefixesTag() {
        let box = Box()
        Logger { box.add($0) }.log(tag: "793765384", "測試")
        #expect(box.lines == ["[793765384] 測試"])
    }

    @Test("沒有標籤時原樣輸出")
    func plainLine() {
        let box = Box()
        Logger { box.add($0) }.log("啟動")
        #expect(box.lines == ["啟動"])
    }

    @Test("silent 什麼都不寫")
    func silentWritesNothing() {
        Logger.silent.log("不應該出現")
    }

    @Test("timestamped 在每行前面加上時分秒")
    func addsTime() {
        let box = Box()
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        let logger = Logger { box.add($0) }.timestamped { fixed }
        logger.log(tag: "x", "測試")

        let expected = fixed.formatted(
            Date.ISO8601FormatStyle(timeZone: .current).time(includingFractionalSeconds: false))
        #expect(box.lines == ["\(expected) [x] 測試"])
    }

    @Test("多行會依序收到")
    func keepsOrder() {
        let box = Box()
        let logger = Logger { box.add($0) }
        logger.log("一")
        logger.log(tag: "x", "二")
        #expect(box.lines == ["一", "[x] 二"])
    }
}

/// 收集 log 的小盒子。測試是同步的，用 class 就夠。
final class Box: @unchecked Sendable {
    private(set) var lines: [String] = []
    func add(_ line: String) { lines.append(line) }
}
