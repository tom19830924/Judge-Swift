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

    @Test("手機上的摘要只留指令、子命令和檔案")
    func briefSummaryKeepsSkeleton() {
        #expect(RunCommandTool.brief("swift build 2>&1 | tail -3") == "swift build …")
        #expect(RunCommandTool.brief("git commit -m \"標題\"") == "git commit")
        #expect(RunCommandTool.brief("cat AGENT.md") == "cat AGENT.md")
        #expect(RunCommandTool.brief("sed -n 1,60p HANDOFF.md") == "sed HANDOFF.md")
        #expect(RunCommandTool.brief("grep -rn \"x\" Sources/") == "grep Sources/")
        #expect(RunCommandTool.brief("ls") == "ls")
    }

    @Test("手機上的摘要不受換行和超長指令影響")
    func briefSummaryStaysShort() {
        let long = "echo " + String(repeating: "a", count: 200)
        #expect(RunCommandTool.brief(long).count <= RunCommandTool.briefWidth)
        // 多行指令只講第一行，省略號表示後面還有
        #expect(RunCommandTool.brief("swift test\nswift build") == "swift test …")
        #expect(makeTool().briefSummary(input: [:]) == nil)
        #expect(makeTool().briefSummary(input: ["command": "swift test 2>&1"]) == "swift test")
    }

    @Test("說明裡寫出逾時的預設值和上限")
    func describesTimeouts() {
        let spec = makeTool().spec
        #expect(spec.name == "run_command")
        #expect(spec.description.contains("120"))
        #expect(spec.description.contains("600"))
        #expect(spec.inputSchema["required"] == ["command"])
    }
}
