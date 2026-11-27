import Testing

@testable import JudgeCore

@Suite("文字處理")
struct TextTests {
    @Test("沒超過上限就原樣回傳")
    func keepsShortText() {
        #expect(truncate("短文字", max: 10) == "短文字")
        #expect(chunked("短文字", max: 10) == ["短文字"])
        #expect(truncateTail("短文字", max: 10) == "短文字")
    }

    @Test("過長的文字保留頭尾")
    func truncatesMiddle() {
        let text = String(repeating: "a", count: 100)
        let result = truncate(text, max: 10)
        #expect(result.hasPrefix("aaaaa\n"))
        #expect(result.hasSuffix("\naaaaa"))
        #expect(result.contains("省略 90 字"))
    }

    @Test("切段以字元為單位，不會切壞中文")
    func chunksByCharacter() {
        #expect(chunked("一二三四五", max: 2) == ["一二", "三四", "五"])
    }

    @Test("截尾會加上省略號")
    func truncatesTail() {
        #expect(truncateTail("一二三四五", max: 3) == "一二…")
    }
}
