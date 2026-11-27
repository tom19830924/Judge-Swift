import Foundation
import Testing

@testable import JudgeKit

@Suite("預設工具組")
struct DefaultToolsTests {
    @Test("五個工具：讀、寫、改、跑指令、問用戶")
    func listsTools() {
        let tools = DefaultTools.all(workdir: "/tmp", secretKeys: [])
        #expect(
            tools.map(\.name) == ["read_file", "write_file", "edit_file", "run_command", "ask"])
    }
}
