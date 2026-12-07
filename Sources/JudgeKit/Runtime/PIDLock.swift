import Foundation

/// 同一個代理人只能跑一個的鎖：啟動時在那個代理人的資料夾寫下 `judge.pid`。
///
/// 鎖是**每個代理人一把**，不是整台機器一把。`judge alice` 和 `judge bob` 照樣能同時跑，
/// 被擋下來的只有「同一個設定檔開第二次」——那會搶同一個 bot token（Telegram 規定
/// 同一個 token 只能有一個 getUpdates，兩邊互踢並不斷收到 409），也會同時寫同一份
/// `judge.db`。最糟的是全程沒有任何提示，用戶只會覺得代理人時好時壞。
///
/// 衝突時**退出的是後來的那個**：先跑的可能正在處理訊息，殺掉它會中斷工作；
/// 要留哪一個交給用戶決定比較安全。
public struct PIDLock: Sendable {
    public let path: String
    let pid: Int32

    /// 判斷某個 pid 現在還活著嗎。注入是為了讓測試能模擬「程式已經不在的殘留檔」。
    public typealias AliveCheck = @Sendable (Int32) -> Bool

    /// 佔用這個代理人：建立只屬於自己的 pid 檔。
    ///
    /// 已經有活著的程式佔著就丟錯；留下來的 pid 檔對應的程式已經不在
    /// （例如被 `kill -9` 殺掉，來不及清理），就直接接手，不要逼用戶手動刪檔。
    public static func acquire(
        path: String,
        pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        isAlive: @escaping AliveCheck = PIDLock.processExists,
    ) throws -> PIDLock {
        // 不能「先看檔案在不在、再寫」：兩個同時啟動的實例會雙雙通過檢查。
        // O_EXCL 讓「建立」這一步由核心保證只有一個會成功。
        // 跑兩圈是因為第一圈可能清掉殘留檔，清完要再搶一次。
        for _ in 0..<2 {
            let descriptor = open(path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if descriptor >= 0 {
                defer { close(descriptor) }
                let line = "\(pid)\n"
                _ = line.withCString { write(descriptor, $0, strlen($0)) }
                return PIDLock(path: path, pid: pid)
            }
            guard let owner = readOwner(path: path) else {
                // 檔案在但內容不是數字（寫到一半被砍）：沒有人認得的鎖，清掉重搶
                try? FileManager.default.removeItem(atPath: path)
                continue
            }
            if owner != pid, isAlive(owner) {
                throw RuntimeError.message(
                    "這個代理人已經在執行（pid \(owner)）。同一個代理人不能同時跑兩個，請先停掉那一個。")
            }
            // 寫著自己的 pid，或是程式已經不在的殘留檔，兩種都可以接手
            try? FileManager.default.removeItem(atPath: path)
        }
        throw RuntimeError.message("無法建立 \(path)")
    }

    /// 放掉鎖。只刪自己寫的那一份：內容換人表示鎖已經被接手，刪掉會害到對方。
    public func release() {
        guard PIDLock.readOwner(path: path) == pid else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    static func readOwner(path: String) -> Int32? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 訊號 0 只做存在性和權限檢查，不會真的送出訊號。
    /// `EPERM` 表示程序在、只是不屬於自己，那也算活著。
    public static let processExists: AliveCheck = { pid in
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }
}
