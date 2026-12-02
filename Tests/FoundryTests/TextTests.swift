import Testing

@testable import Foundry

@Suite("文字處理")
struct TextTests {
    @Test("沒超過上限就原樣回傳")
    func keepsShortText() {
        #expect("短文字".truncatedMiddle(max: 10) == "短文字")
        #expect("短文字".chunked(max: 10) == ["短文字"])
        #expect("短文字".truncated(max: 10) == "短文字")
    }

    @Test("過長的文字保留頭尾")
    func truncatesMiddle() {
        let text = String(repeating: "a", count: 100)
        let result = text.truncatedMiddle(max: 10)
        #expect(result.hasPrefix("aaaaa\n"))
        #expect(result.hasSuffix("\naaaaa"))
        #expect(result.contains("省略 90 字"))
    }

    @Test("切段以字元為單位，不會切壞中文")
    func chunksByCharacter() {
        #expect("一二三四五".chunked(max: 2) == ["一二", "三四", "五"])
    }

    @Test("截尾會加上省略號")
    func truncatesTail() {
        #expect("一二三四五".truncated(max: 3) == "一二…")
    }

    @Test("單行又不長就原樣回傳")
    func keepsSingleLine() {
        #expect("swift build".firstLine(max: 80) == "swift build")
    }

    @Test("多行只取第一行，並標出後面還有東西")
    func takesFirstLine() {
        #expect("git commit -m \"標題\n\n內文\"".firstLine(max: 80) == "git commit -m \"標題…")
    }

    @Test("第一行太長就截斷，省略號不會重複")
    func truncatesFirstLine() {
        let text = String(repeating: "a", count: 100) + "\nb"
        let result = text.firstLine(max: 10)
        #expect(result == String(repeating: "a", count: 9) + "…")
    }

    @Test("補空格到指定寬度，兩邊各一種")
    func padsToWidth() {
        #expect("12".paddedLeft(to: 5) == "   12")
        #expect("abc".paddedRight(to: 5) == "abc  ")
    }

    @Test("已經夠長就不補")
    func keepsLongerText() {
        #expect("123456".paddedLeft(to: 5) == "123456")
        #expect("123456".paddedRight(to: 5) == "123456")
    }

    @Test("裸詞排除選項和引號字串")
    func identifiesBareWords() {
        #expect("build".isBareWord)
        #expect("Sources/".isBareWord)
        #expect("-rn".isBareWord == false)
        #expect("\"標題\"".isBareWord == false)
        #expect("'x'".isBareWord == false)
        #expect("$HOME".isBareWord == false)
        #expect("".isBareWord == false)
    }

    @Test("含斜線或副檔名才算路徑")
    func identifiesPaths() {
        #expect("Sources/".looksLikePath)
        #expect("AGENT.md".looksLikePath)
        #expect("a/b.swift".looksLikePath)
        #expect("build".looksLikePath == false)
        // 開頭的點是當前目錄，不是副檔名
        #expect(".".looksLikePath == false)
        #expect("..".looksLikePath == false)
    }

    @Test("路徑只留最後一段")
    func takesLastPathSegment() {
        #expect("Sources/JudgeKit/Runtime/Agent.swift".lastPathSegment == "Agent.swift")
        #expect("AGENT.md".lastPathSegment == "AGENT.md")
        #expect("Sources/Tools/".lastPathSegment == "Tools")
        #expect("".lastPathSegment == "")
    }
}
