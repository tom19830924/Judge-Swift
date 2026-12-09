import Testing

@testable import TelegramKit

@Suite("TelegramPicker")
struct TelegramPickerTests {
    func labels(_ picker: TelegramPicker) -> [[String]] {
        picker.markup.rows.map { $0.map(\.text) }
    }

    @Test("每個選項一列，按一下就選定；只有一頁時沒有換頁按鈕")
    func chooses() {
        var picker = TelegramPicker(options: ["a", "b"], prefix: "#x:")
        #expect(labels(picker) == [["a"], ["b"]])
        #expect(picker.handle("#x:c1") == .chosen("b"))
    }

    @Test("選項多時分頁；標記的選項前面有 ▶，一打開就停在它那一頁")
    func pagesAndMarks() {
        var picker = TelegramPicker(options: ["a", "b", "c"], pageSize: 2, prefix: "#x:", marked: "c")
        #expect(picker.page == 1)
        #expect(labels(picker) == [["▶ c"], ["◀ 上一頁"]])
        #expect(picker.handle("#x:p0") == .paged)
        #expect(labels(picker) == [["a"], ["b"], ["下一頁 ▶"]])
    }

    @Test("別人的按鈕或編號不對時回 nil、什麼都不改")
    func ignoresInvalid() {
        var picker = TelegramPicker(options: ["a"], prefix: "#x:")
        for data in ["#y:c0", "#x:c5", "#x:p3", "#x:zz", "a"] { #expect(picker.handle(data) == nil) }
        #expect(picker.page == 0)
    }
}
