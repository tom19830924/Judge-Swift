import Foundation
import Foundry

/// 在工作目錄用 bash 執行指令。
public struct RunCommandTool: Tool {
    public static let defaultTimeout = 120
    public static let maxTimeout = 600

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

    /// 指令可能很長又多行，log 只留第一個詞（git、swift、xcodebuild…），看得出在做哪類事就夠
    public func summary(input: [String: JSONValue]) -> String? {
        input["command"]?.stringValue?.split(whereSeparator: \.isWhitespace).first.map(String.init)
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
