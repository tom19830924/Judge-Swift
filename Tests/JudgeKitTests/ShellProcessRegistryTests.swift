import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("正在執行的指令名冊")
struct ShellProcessRegistryTests {
    let context = ToolContext(chatID: "1", logger: .silent)

    func makeTempDir() throws -> String {
        let dir = NSTemporaryDirectory() + "judge-registry-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 等檔案裡出現一個 pid
    func waitForPID(in path: String) async throws -> pid_t {
        for _ in 0..<200 {
            if let text = try? String(contentsOfFile: path, encoding: .utf8),
                let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
            {
                return pid
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw ToolError.failed("子程序沒有在時間內啟動")
    }

    func stillAlive(_ pid: pid_t) async throws -> Bool {
        for _ in 0..<200 {
            if kill(pid, 0) != 0 { return false }
            try await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    @Test("指令跑完就從名冊移除，不會越積越多")
    func removesFinishedCommands() async throws {
        let registry = ShellProcessRegistry()
        let tool = RunCommandTool(workdir: "/tmp", environment: [:], registry: registry)
        #expect(registry.count == 0)
        _ = try await tool.run(input: ["command": "true"], context: context)
        #expect(registry.count == 0, "跑完的指令留在名冊裡，中斷時會對死掉的程序送訊號")
    }

    @Test("執行中的指令會登記進名冊")
    func registersRunningCommands() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let pidFile = dir + "/child.pid"
        let registry = ShellProcessRegistry()
        let tool = RunCommandTool(workdir: dir, environment: [:], registry: registry)

        let running = Task {
            try await tool.run(
                input: ["command": .string("echo $$ > \(pidFile); sleep 300")], context: context)
        }
        _ = try await waitForPID(in: pidFile)
        #expect(registry.count == 1)

        running.cancel()
        _ = try? await running.value
    }

    @Test("killAll 把正在跑的指令連孫程序一起終止")
    func killAllReachesGrandchildren() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let pidFile = dir + "/grand.pid"
        let registry = ShellProcessRegistry()
        let tool = RunCommandTool(workdir: dir, environment: [:], registry: registry)

        // 內層的 `:` 擋掉 bash 的 exec 最佳化，確保真的生出一層孫程序
        let running = Task {
            try await tool.run(
                input: [
                    "command": .string("bash -c ':; echo $$ > \(pidFile); sleep 300' & sleep 300")
                ], context: context)
        }
        let grandchild = try await waitForPID(in: pidFile)

        #expect(registry.killAll(reason: "測試中斷") == 1)
        #expect(registry.count == 0, "收掉之後名冊要清空")

        let alive = try await stillAlive(grandchild)
        if alive { kill(grandchild, SIGKILL) }
        #expect(alive == false, "孫程序沒被收掉，judge 退出後它會繼續跑")

        _ = try? await running.value
    }

    @Test("沒有指令在跑的時候 killAll 回報 0")
    func killAllWithNothingRunning() {
        #expect(ShellProcessRegistry().killAll(reason: "測試中斷") == 0)
    }
}
