import Testing

@testable import JudgeKit

@Suite("MenuChecklist")
struct MenuChecklistTests {
    func labels(_ list: MenuChecklist) -> [[String]] {
        list.rows.map { $0.map(\.label) }
    }

    @Test("每個選項一列，最後是完成；只有一頁時沒有換頁按鈕")
    func singlePage() {
        let list = MenuChecklist(options: ["a", "b"], prefix: "#x:")
        #expect(labels(list) == [["☐ a"], ["☐ b"], ["完成"]])
        #expect(list.rows.map { $0.map(\.data) } == [["#x:t0"], ["#x:t1"], ["#x:done"]])
    }

    @Test("點一下勾選、再點一下取消，chosen 照勾選的順序")
    func togglesInOrder() {
        var list = MenuChecklist(options: ["a", "b", "c"], prefix: "#x:")
        #expect(list.handle("#x:t2") == .toggled)
        #expect(list.handle("#x:t0") == .toggled)
        #expect(list.chosen == ["c", "a"])
        #expect(labels(list).prefix(3) == [["☑ a"], ["☐ b"], ["☑ c"]])
        #expect(list.handle("#x:t2") == .toggled)
        #expect(list.chosen == ["a"])
    }

    @Test("選項多時分頁，換頁按鈕只在有上一頁、下一頁時出現")
    func pages() {
        var list = MenuChecklist(options: ["a", "b", "c", "d", "e"], pageSize: 2, prefix: "#x:")
        #expect(list.pageCount == 3)
        #expect(labels(list) == [["☐ a"], ["☐ b"], ["下一頁 ▶"], ["完成"]])
        #expect(list.handle("#x:p1") == .paged)
        #expect(labels(list) == [["☐ c"], ["☐ d"], ["◀ 上一頁", "下一頁 ▶"], ["完成"]])
        #expect(list.handle("#x:p2") == .paged)
        #expect(labels(list) == [["☐ e"], ["◀ 上一頁"], ["完成"]])
    }

    @Test("完成；別人的按鈕或編號不對時回 nil、什麼都不改")
    func doneAndInvalid() {
        var list = MenuChecklist(options: ["a"], prefix: "#x:")
        #expect(list.handle("#x:done") == .done)
        for data in ["#y:t0", "#x:t5", "#x:p9", "#x:zz", "a"] { #expect(list.handle(data) == nil) }
        #expect(list.chosen.isEmpty && list.page == 0)
    }
}
