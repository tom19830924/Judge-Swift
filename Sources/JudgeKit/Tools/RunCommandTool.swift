import Foundation
import Foundry

/// 在工作目錄用 bash 執行指令。
public struct RunCommandTool: Tool {
    public static let defaultTimeout = 120
    public static let maxTimeout = 600
    /// 抽完骨架還是太長時的保險上限。正常的指令根本碰不到。
    static let briefWidth = 60

    let workdir: String
    /// 傳給子程序的環境變數。機密（API key、bot token）在組裝時就拿掉了。
    let environment: [String: String]

    public init(workdir: String, environment: [String: String]) {
        self.workdir = workdir
        self.environment = environment
    }

    /// 從目前的環境變數出發，拿掉指定的機密
    public init(workdir: String, secretKeys: some Sequence<String>) {
        var environment = ProcessInfo.processInfo.environment
        for key in secretKeys { environment[key] = nil }
        self.init(workdir: workdir, environment: environment)
    }

    public var spec: ToolSpec {
        ToolSpec(
            name: "run_command",
            description:
                "在工作目錄用 bash 執行指令，回傳輸出和結束碼。沒有 stdin，不能執行需要互動輸入的指令。"
                + "預設逾時 \(Self.defaultTimeout) 秒，最多 \(Self.maxTimeout) 秒。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "command": ["type": "string", "description": "要執行的 bash 指令"],
                    "timeout_seconds": ["type": "number", "description": "逾時秒數"],
                ],
                "required": ["command"],
            ],
        )
    }

    /// 指令可能很長又多行，log 只留第一行，長的截掉。細節欄在最右邊，長一點不傷對齊，
    /// 真正會毀掉版面的是換行。
    public func summary(input: [String: JSONValue]) -> String? {
        input["command"]?.stringValue?.firstLine(max: 80)
    }

    /// 手機上的狀態訊息只給一行的空間，所以抽出「在做什麼」就好：指令、子命令、檔案。
    public func briefSummary(input: [String: JSONValue]) -> String? {
        guard let command = input["command"]?.stringValue else { return nil }
        return Self.brief(command)
    }

    /// 從一整行 bash 指令抽出看得懂的骨架，例如
    /// `swift test 2>&1 | tail -5` → `swift test`、`sed -n 1,60p HANDOFF.md` → `sed HANDOFF.md`。
    ///
    /// 這是啟發式的：猜錯頂多顯示得少一點，不會破版，所以不值得為了精準去解析 bash 語法。
    /// 真正重要的是不顯示管線、重導向這些「怎麼做」的雜訊。
    static func brief(_ command: String) -> String {
        // 換行和管線接起來的後段都只是「怎麼做」，第一段就夠認出在做什麼。
        // 只切 && 不切單一個 &，否則 `2>&1` 會被誤認成兩段。
        let normalized = command.replacingOccurrences(of: "&&", with: "\n")
        let segments = normalized.split(whereSeparator: { $0.isNewline || "|;".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = segments.first else { return "" }

        // 重導向講的是輸出跑去哪，不是在做什麼
        let words = first.split(separator: " ").map(String.init)
            .filter { !$0.contains(">") && !$0.contains("<") }
        guard let name = words.first else { return first.truncated(max: Self.briefWidth) }

        var parts = [name]
        let rest = words.dropFirst()
        // 第二個裸詞通常是子命令（git commit、swift test），選項和引號字串不是
        if let second = rest.first, second.isBareWord { parts.append(second) }
        // 檔案名多半是最後一個像路徑的裸詞，補上才看得出動到哪個檔
        if let path = rest.last(where: { $0.isBareWord && $0.looksLikePath }),
            !parts.contains(path)
        {
            parts.append(path)
        }
        // 後面還有別段就標出來，免得「swift build」看起來像指令的全部
        if segments.count > 1 { parts.append("…") }
        return parts.joined(separator: " ").truncated(max: Self.briefWidth)
    }

    public func run(input: [String: JSONValue], context: ToolContext) async throws -> String {
        let command = try input.requireString("command")
        let requested = try input.optionalInt("timeout_seconds", default: Self.defaultTimeout)
        let seconds = min(max(requested, 1), Self.maxTimeout)
        let process = ShellProcess(command: command, workdir: workdir, environment: environment)
        do {
            try process.start()
        } catch {
            return "無法執行：\(error.localizedDescription)"
        }

        // 逾時就終止；指令自己先結束的話，看門狗會被取消
        let watchdog = Task {
            try await Task.sleep(for: .seconds(seconds))
            process.stop(reason: "逾時（\(seconds) 秒）已終止")
        }
        await withTaskCancellationHandler {
            await process.wait()
        } onCancel: {
            process.stop(reason: "已被中止")
        }
        watchdog.cancel()
        return process.result
    }
}

/// 一個執行中的 bash 子程序：收集輸出、管逾時和中止。
///
/// Foundation 的 Process 不讓我們把子程序放進新的程序群組，所以只能對 bash 本身送訊號。
/// 因此終止後不無限等輸出管線關閉（孫程序可能還握著），等一小段時間就收工。
final class ShellProcess: @unchecked Sendable {
    /// 送出 SIGTERM 後給程式收尾的時間，超過就 SIGKILL
    static let killGrace = Duration.milliseconds(1500)
    /// 程序結束後再等多久收尾端的輸出
    static let drainGrace = Duration.milliseconds(500)

    private let process = Process()
    private let pipe = Pipe()
    private let lock = NSLock()
    private var output = Data()
    /// 不是自然結束時，要顯示給模型看的原因
    private var stopReason: String?
    private var exited = false
    private var sawEOF = false
    private var finished = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(command: String, workdir: String, environment: [String: String]) {
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = URL(fileURLWithPath: workdir, isDirectory: true)
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
    }

    func start() throws {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            // 空的代表管線關閉（EOF）
            if data.isEmpty {
                noteEOF()
            } else {
                lock.withLock { output.append(data) }
            }
        }
        // 要在 run 之前設好，否則很快結束的指令可能錯過通知
        process.terminationHandler = { [weak self] _ in self?.noteExit() }
        try process.run()
    }

    /// 等指令結束、輸出也收完
    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if finished {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
    }

    /// 先 SIGTERM 讓程式自己收尾，寬限時間過了還在就 SIGKILL。只會生效一次。
    func stop(reason: String) {
        let first = lock.withLock {
            guard stopReason == nil else { return false }
            stopReason = reason
            return true
        }
        guard first, process.isRunning else { return }
        process.terminate()
        Task { [process] in
            try? await Task.sleep(for: Self.killGrace)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// 結束後的輸出和狀態，組成給模型看的一段文字
    var result: String {
        lock.withLock {
            let text = String(decoding: output, as: UTF8.self).truncatedMiddle()
            let status = stopReason ?? "結束碼 \(process.terminationStatus)"
            return "\(text.isEmpty ? "（沒有輸出）" : text)\n[\(status)]"
        }
    }

    private func noteExit() {
        lock.withLock { exited = true }
        finishIfReady()
        // 孫程序握著管線時等不到 EOF，等一下就收工，不要卡住整個代理人
        Task { [weak self] in
            try? await Task.sleep(for: Self.drainGrace)
            self?.finish()
        }
    }

    private func noteEOF() {
        lock.withLock { sawEOF = true }
        finishIfReady()
    }

    private func finishIfReady() {
        let ready = lock.withLock { exited && sawEOF }
        if ready { finish() }
    }

    private func finish() {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let waiter = continuation
            continuation = nil
            return waiter
        }
        waiter?.resume()
    }
}
