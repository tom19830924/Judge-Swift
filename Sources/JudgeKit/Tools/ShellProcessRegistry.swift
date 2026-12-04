import Foundation
import Foundry

/// 目前正在執行的指令，用來在整個程式被中斷時把它們一起收掉。
///
/// Ctrl+C 只會送給「前景程序群組」，而 judge 跑的指令被放在各自獨立的程序群組裡
/// （見 ``ShellProcess``），所以 Ctrl+C 根本打不到它們：judge 當場死掉，它叫起來的
/// `swift build` 還是會在背景跑完。跨出終端機群組的代價就是得自己轉發這個中斷，
/// 這份名冊就是為了知道「要轉發給誰」（照 Hermes 的 `kill_live_foreground_processes`）。
///
/// 用鎖而不是 actor：訊號處理那一側是同步的，不能 await。
public final class ShellProcessRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var live: [ObjectIdentifier: ShellProcess] = [:]

    public init() {}

    func add(_ process: ShellProcess) {
        lock.withLock { live[ObjectIdentifier(process)] = process }
    }

    func remove(_ process: ShellProcess) {
        _ = lock.withLock { live.removeValue(forKey: ObjectIdentifier(process)) }
    }

    /// 正在執行的指令數量
    public var count: Int { lock.withLock { live.count } }

    /// 把正在執行的指令整串強制終止，回傳處理了幾個。
    ///
    /// 直接 SIGKILL 不給 SIGTERM 的寬限時間：呼叫端接著就要讓整個程式退出，
    /// 等不到那 1.5 秒。真的等下去的話，不理會 SIGTERM 的指令會活得比 judge 還久，
    /// 正好是這件事要防的情況。
    @discardableResult
    public func killAll(reason: String) -> Int {
        let processes = lock.withLock {
            let all = Array(live.values)
            live.removeAll()
            return all
        }
        for process in processes { process.forceStop(reason: reason) }
        return processes.count
    }
}
