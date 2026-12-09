import Testing

@testable import JudgeKit

@Suite("終端機選單")
struct TerminalMenuTests {
    @Test("方向鍵、Enter、Ctrl+C 認得出來，其他鍵不理")
    func parsesKeys() {
        #expect(TerminalMenu.key(from: [0x1B, 0x5B, 0x41]) == .up)
        #expect(TerminalMenu.key(from: [0x1B, 0x4F, 0x42]) == .down)
        #expect(TerminalMenu.key(from: [0x0D]) == .enter)
        #expect(TerminalMenu.key(from: [0x03]) == .cancel)
        #expect(TerminalMenu.key(from: [0x61]) == nil)
    }

    @Test("上下移動到頭會繞回另一端，Enter 回傳選中的那個")
    func movesAndChooses() {
        var state = TerminalMenu.State(options: ["alpha", "beta", "gamma"])
        #expect(state.lines == ["❯ alpha", "  beta", "  gamma"])
        #expect(state.handle(.up) == nil)
        #expect(state.selected == 2)
        #expect(state.handle(.down) == nil)
        #expect(state.handle(.down) == nil)
        #expect(state.lines == ["  alpha", "❯ beta", "  gamma"])
        #expect(state.handle(.enter) == .chosen("beta"))
    }

    @Test("Ctrl+C 是取消")
    func cancels() {
        var state = TerminalMenu.State(options: ["alpha", "beta"])
        #expect(state.handle(.cancel) == .cancelled)
    }

    @Test("輸入編號的選單：打錯會再問，編號和名稱都可以")
    func numberedMenu() throws {
        var answers = ["x", "9", "2"]
        var printed: [String] = []
        let chosen = try TerminalMenu.numberedMenu(
            title: "選一個", options: ["alpha", "beta"],
            input: { answers.isEmpty ? nil : answers.removeFirst() },
            output: { printed.append($0) })
        #expect(chosen == "beta")
        #expect(printed.contains("  1) alpha"))
        #expect(printed.filter { $0.contains("請輸入 1 到 2") }.count == 2)

        var byName = ["alpha"]
        let named = try TerminalMenu.numberedMenu(
            title: "選一個", options: ["alpha", "beta"],
            input: { byName.isEmpty ? nil : byName.removeFirst() },
            output: { _ in })
        #expect(named == "alpha")
    }

    @Test("輸入結束（沒有人可以回答）時報錯，不會卡住")
    func numberedMenuEndsOnEOF() {
        #expect(throws: RuntimeError.self) {
            try TerminalMenu.numberedMenu(title: "選一個", options: ["alpha"], input: { nil }, output: { _ in })
        }
    }
}
