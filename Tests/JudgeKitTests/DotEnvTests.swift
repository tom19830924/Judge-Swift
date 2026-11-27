import Foundation
import Testing

@testable import JudgeKit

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
