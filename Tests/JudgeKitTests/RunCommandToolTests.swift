import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("執行指令的工具")
struct RunCommandToolTests {
    let context = ToolContext(chatID: "1", logger: .silent)

    func makeTool(workdir: String = "/tmp", environment: [String: String] = [:]) -> RunCommandTool {
        RunCommandTool(workdir: workdir, environment: environment)
    }

    @Test("回傳標準輸出和結束碼")
    func capturesOutput() async throws {
        let output = try await makeTool().run(input: ["command": "echo 哈囉"], context: context)
        #expect(output.contains("哈囉"))
        #expect(output.contains("[結束碼 0]"))
    }

    @Test("標準錯誤也收進來，結束碼照實回報")
    func capturesStderrAndExitCode() async throws {
        let output = try await makeTool().run(
            input: ["command": "echo 壞了 >&2; exit 3"], context: context)
        #expect(output.contains("壞了"))
        #expect(output.contains("[結束碼 3]"))
    }

    @Test("沒有輸出時講明白，不是回空字串")
    func notesEmptyOutput() async throws {
        let output = try await makeTool().run(input: ["command": "true"], context: context)
        #expect(output.hasPrefix("（沒有輸出）"))
    }

    @Test("指令在指定的工作目錄裡跑")
    func runsInWorkdir() async throws {
        let dir = NSTemporaryDirectory() + "judge-run-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try "內容".write(toFile: dir + "/mark.txt", atomically: true, encoding: .utf8)

        let output = try await makeTool(workdir: dir).run(
            input: ["command": "cat mark.txt"], context: context)
        #expect(output.contains("內容"))
    }

    @Test("只傳入指定的環境變數，機密不會流進子程序")
    func passesEnvironment() async throws {
        let tool = makeTool(environment: ["VISIBLE": "yes"])
        let output = try await tool.run(
            input: ["command": "echo [$VISIBLE][$SECRET_TOKEN]"], context: context)
        #expect(output.contains("[yes][]"))
    }

    @Test("機密的環境變數會從目前環境拿掉")
    func stripsSecrets() {
        setenv("JUDGE_TEST_SECRET", "s3cret", 1)
        defer { unsetenv("JUDGE_TEST_SECRET") }
        let tool = RunCommandTool(workdir: "/tmp", secretKeys: ["JUDGE_TEST_SECRET"])
        #expect(tool.environment["JUDGE_TEST_SECRET"] == nil)
        #expect(tool.environment["PATH"] != nil)
    }

    @Test("逾時會終止指令並說明原因")
    func stopsOnTimeout() async throws {
        let output = try await makeTool().run(
            input: ["command": "sleep 30", "timeout_seconds": 1], context: context)
        #expect(output.contains("逾時（1 秒）已終止"))
    }

    @Test("逾時秒數會夾在允許範圍內")
    func clampsTimeout() async throws {
        // 0 會被夾成 1 秒，所以還是會逾時而不是立刻失敗
        let output = try await makeTool().run(
            input: ["command": "sleep 30", "timeout_seconds": 0], context: context)
        #expect(output.contains("逾時（1 秒）已終止"))
    }

    @Test("取消時終止指令")
    func stopsOnCancel() async throws {
        let tool = makeTool()
        let task = Task {
            try await tool.run(input: ["command": "sleep 30"], context: context)
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        #expect(try await task.value.contains("已被中止"))
    }

    @Test("太長的輸出會截斷中間")
    func truncatesOutput() async throws {
        let output = try await makeTool().run(
            input: ["command": "for i in $(seq 1 40000); do echo 0123456789; done"], context: context)
        #expect(output.contains("省略"))
    }

    @Test("缺少 command 參數就報錯")
    func requiresCommand() async throws {
        await #expect(throws: ToolError.self) {
            try await makeTool().run(input: [:], context: context)
        }
    }

    @Test("log 摘要取指令的第一行")
    func summarizesCommand() {
        let tool = makeTool()
        #expect(
            tool.summary(input: ["command": "swift build 2>&1 | tail -2"]) == "swift build 2>&1 | tail -2")
        #expect(tool.summary(input: ["command": "git commit -m \"標題\n\n內文\""]) == "git commit -m \"標題…")
        #expect(tool.summary(input: [:]) == nil)
    }

    @Test("說明裡寫出逾時的預設值和上限")
    func describesTimeouts() {
        let spec = makeTool().spec
        #expect(spec.name == "run_command")
        #expect(spec.description.contains("120"))
        #expect(spec.description.contains("600"))
        #expect(spec.inputSchema["required"] == ["command"])
    }

    // MARK: - 殺得乾淨

    /// 生出一層孫程序的指令。內層多一個 `:` 是必要的：bash 看到 `bash -c '單一指令'`
    /// 會直接 exec 掉那個指令，根本不會多出一層程序，測不到要測的東西。
    func grandchildCommand(pidFile: String) -> String {
        "bash -c ':; echo $$ > \(pidFile); sleep 300' & sleep 300"
    }

    /// 等孫程序把自己的 pid 寫出來
    func waitForGrandchild(pidFile: String) async throws -> pid_t {
        for _ in 0..<200 {
            if let text = try? String(contentsOfFile: pidFile, encoding: .utf8),
                let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
            {
                return pid
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw ToolError.failed("孫程序沒有在時間內啟動")
    }

    /// 等某個 pid 真的消失。回傳還活著就是沒死成。
    func stillAlive(_ pid: pid_t) async throws -> Bool {
        for _ in 0..<200 {
            if kill(pid, 0) != 0 { return false }
            try await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    func makeTempDir() throws -> String {
        let dir = NSTemporaryDirectory() + "judge-kill-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("被取消時連孫程序一起終止，不留孤兒")
    func cancellationKillsGrandchildren() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let pidFile = dir + "/grand.pid"

        let tool = makeTool(workdir: dir)
        let running = Task {
            try await tool.run(
                input: ["command": .string(grandchildCommand(pidFile: pidFile))], context: context)
        }
        let grandchild = try await waitForGrandchild(pidFile: pidFile)
        #expect(kill(grandchild, 0) == 0, "孫程序應該還活著才測得下去")

        running.cancel()
        _ = try? await running.value
        let alive = try await stillAlive(grandchild)
        if alive { kill(grandchild, SIGKILL) }
        #expect(alive == false, "孫程序變成孤兒，會繼續在背景跑完")
    }

    @Test("指令不理會 SIGTERM 時，升級的 SIGKILL 也打整個群組")
    func escalationKillsWholeGroup() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let pidFile = dir + "/grand.pid"
        // `trap "" TERM` 讓整串都不理會 SIGTERM（被忽略的訊號會被子程序繼承），
        // 逼程式走到寬限時間之後的 SIGKILL。這一段才是會漏掉孫程序的那條路。
        let command = "trap '' TERM; bash -c ':; echo $$ > \(pidFile); sleep 300' & sleep 300"

        let tool = makeTool(workdir: dir)
        let running = Task {
            try await tool.run(input: ["command": .string(command)], context: context)
        }
        let grandchild = try await waitForGrandchild(pidFile: pidFile)
        running.cancel()
        _ = try? await running.value

        let alive = try await stillAlive(grandchild)
        if alive { kill(grandchild, SIGKILL) }
        #expect(alive == false, "SIGKILL 只打到 bash，孫程序繼續活著")
    }

    @Test("逾時時連孫程序一起終止")
    func timeoutKillsGrandchildren() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let pidFile = dir + "/grand.pid"

        let tool = makeTool(workdir: dir)
        let running = Task {
            try await tool.run(
                input: [
                    "command": .string(grandchildCommand(pidFile: pidFile)), "timeout_seconds": 1,
                ], context: context)
        }
        let grandchild = try await waitForGrandchild(pidFile: pidFile)
        let output = try await running.value
        #expect(output.contains("逾時"))

        let alive = try await stillAlive(grandchild)
        if alive { kill(grandchild, SIGKILL) }
        #expect(alive == false, "逾時之後孫程序還在跑")
    }

    @Test("子程序被放進獨立的程序群組，才殺得到整串子孫")
    func childGetsOwnProcessGroup() throws {
        let shell = ShellProcess(command: "sleep 300", workdir: "/tmp", environment: [:])
        try shell.start()
        defer { shell.forceStop(reason: "測試結束") }
        let pid = shell.processIdentifier
        #expect(getpgid(pid) != getpgid(0), "跟 judge 同一組的話，對群組送訊號會把 judge 自己殺掉")
    }

    @Test("查得到程序的啟動時間，用來辨認 pid 有沒有被回收給別人")
    func readsProcessStartTime() {
        #expect(ShellProcess.startTime(of: getpid()) != nil)
        // pid 0 是核心的 swapper，查不到也不該當成「還是我們那個程序」
        #expect(ShellProcess.startTime(of: -1) == nil)
    }
}
