import Foundation
import Foundry

/// 在工作目錄用 bash 執行指令。
public struct RunCommandTool: Tool {
    public static let defaultTimeout = 120
    public static let maxTimeout = 600

    let workdir: String
    /// 傳給子程序的環境變數。機密（API key、bot token）在組裝時就拿掉了。
    let environment: [String: String]
    /// 正在執行的指令名冊。整個程式被中斷時要靠它找回這些指令，
    /// 否則 judge 死了、它叫起來的指令還在背景跑完。
    let registry: ShellProcessRegistry

    public init(
        workdir: String, environment: [String: String],
        registry: ShellProcessRegistry = ShellProcessRegistry(),
    ) {
        self.workdir = workdir
        self.environment = environment
        self.registry = registry
    }

    /// 從目前的環境變數出發，拿掉指定的機密
    public init(
        workdir: String, secretKeys: some Sequence<String>,
        registry: ShellProcessRegistry = ShellProcessRegistry(),
    ) {
        var environment = ProcessInfo.processInfo.environment
        for key in secretKeys { environment[key] = nil }
        self.init(workdir: workdir, environment: environment, registry: registry)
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
        registry.add(process)
        defer { registry.remove(process) }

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
/// 終止時對**整個程序群組**送訊號，不是只對 bash 本身。Foundation 會把子程序放進獨立的
/// 程序群組（實測 pgid == 子程序的 pid），所以 `kill(-pgid, …)` 一次就能終止 bash 叫出來的
/// 整串子孫。只打 bash 的話，`swift build` 那種會生孫程序的指令會留下孤兒，繼續在背景跑完，
/// 「已終止」就只是看起來終止了。
///
/// 終止後不無限等輸出管線關閉（孫程序可能還握著），等一小段時間就收工。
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
    /// 子程序的程序群組，``start()`` 之後才有。跟 judge 自己同一組時是 nil：
    /// 那種情況下對群組送訊號會把 judge 自己也殺掉，只能單獨打子程序。
    private var group: pid_t?
    /// 群組首領的啟動時間。pid 用完會被系統回收給別的程序，送訊號前要比對這個，
    /// 確認那個號碼還是當初那個程序，不是接手同一個 pid 的陌生人。
    private var groupStart: timeval?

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
        noteProcessGroup()
    }

    /// 記下子程序的程序群組，之後才能一次終止整串子孫。
    ///
    /// 同一組時刻意不記：那代表 Foundation 沒有另開群組，`kill(-pgid, …)` 會連 judge
    /// 自己一起殺掉。差一個負號的後果是代理人自殺，所以寧可退化成只終止 bash 本身。
    private func noteProcessGroup() {
        let pgid = getpgid(process.processIdentifier)
        guard pgid > 0, pgid != getpgid(0) else { return }
        lock.withLock {
            group = pgid
            groupStart = Self.startTime(of: pgid)
        }
    }

    /// 子程序（bash 本身）的 pid
    var processIdentifier: pid_t { process.processIdentifier }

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
        guard first else { return }
        // 刻意不看 process.isRunning：bash 自己可能已經結束，而它開的子孫還活著握著管線，
        // 那正是最需要對整個群組送訊號的時候。送不出去由 signal 自己判斷。
        signal(SIGTERM)
        // 捕捉數值而不是 self：這個物件可能在寬限時間內就被釋放掉（run 已經回傳），
        // 但升級成 SIGKILL 這件事還是要做完
        let (pid, group, groupStart) = lock.withLock {
            (process.processIdentifier, self.group, self.groupStart)
        }
        Task {
            try? await Task.sleep(for: Self.killGrace)
            Self.signal(SIGKILL, pid: pid, group: group, groupStart: groupStart)
        }
    }

    /// 馬上 SIGKILL 整個群組，不給寬限時間：呼叫端接著就要讓整個程式退出了，
    /// 等不到「SIGTERM 之後再升級」那一段（照 Hermes 的 `kill_live_foreground_processes(now:)`）。
    func forceStop(reason: String) {
        lock.withLock {
            if stopReason == nil { stopReason = reason }
        }
        signal(SIGKILL)
    }

    private func signal(_ sig: Int32) {
        let (pid, group, groupStart) = lock.withLock {
            (process.processIdentifier, self.group, self.groupStart)
        }
        Self.signal(sig, pid: pid, group: group, groupStart: groupStart)
    }

    /// 對整個程序群組送訊號。
    ///
    /// 群組首領的啟動時間對不上時什麼都不做：那個 pid 可能已經被系統回收給不相干的程序，
    /// 照號碼送下去會殺到陌生人。寧可漏掉一個孤兒程序，也不要誤殺別人的程式
    /// （Hermes 踩過這個坑，見他們的 #43044）。
    private static func signal(_ sig: Int32, pid: pid_t, group: pid_t?, groupStart: timeval?) {
        guard let group else {
            // 沒有獨立群組（跟 judge 同一組），只能單獨終止子程序
            kill(pid, sig)
            return
        }
        guard let groupStart, let now = startTime(of: group),
            now.tv_sec == groupStart.tv_sec, now.tv_usec == groupStart.tv_usec
        else { return }
        guard kill(-group, sig) == -1, errno == EPERM else { return }
        // macOS 在「群組只剩沒被回收的殭屍程序」時回 EPERM 而不是 ESRCH。
        // 這時對群組整體送不出訊號，退回單獨打首領（上一行才剛確認過它還是我們的）。
        kill(pid, sig)
    }

    /// 程序的啟動時間。查不到（程序已經不在了）就是 nil。
    ///
    /// pid 加上啟動時間才是一個程序的身分：光看 pid 分不出「還是原來那個」和
    /// 「號碼被回收給新的程序」。
    static func startTime(of pid: pid_t) -> timeval? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_proc.p_starttime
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
