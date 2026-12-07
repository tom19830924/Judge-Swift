import Foundation
import Testing

@testable import JudgeKit

@Suite("代理人佔用鎖")
struct PIDLockTests {
    func withTempDir(_ body: (String) throws -> Void) rethrows {
        let dir = NSTemporaryDirectory() + "judge-pidlock-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try body(dir)
    }

    @Test("取得鎖會寫下自己的 pid")
    func writesOwnPID() throws {
        try withTempDir { dir in
            let path = dir + "/judge.pid"
            let lock = try PIDLock.acquire(path: path, pid: 4242, isAlive: { _ in true })
            #expect(PIDLock.readOwner(path: path) == 4242)
            lock.release()
        }
    }

    @Test("已經有活著的程式佔著就擋下來，訊息帶上 pid")
    func rejectsWhenOwnerAlive() throws {
        try withTempDir { dir in
            let path = dir + "/judge.pid"
            _ = try PIDLock.acquire(path: path, pid: 4242, isAlive: { _ in true })
            do {
                _ = try PIDLock.acquire(path: path, pid: 9999, isAlive: { _ in true })
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect(error.message.contains("已經在執行"))
                #expect(error.message.contains("4242"))
            }
            // 被擋下來的那個不可以動到鎖
            #expect(PIDLock.readOwner(path: path) == 4242)
        }
    }

    @Test("程式已經不在的殘留檔可以直接接手")
    func takesOverStaleFile() throws {
        try withTempDir { dir in
            let path = dir + "/judge.pid"
            try "4242\n".write(toFile: path, atomically: true, encoding: .utf8)
            let lock = try PIDLock.acquire(path: path, pid: 9999, isAlive: { _ in false })
            #expect(PIDLock.readOwner(path: path) == 9999)
            lock.release()
        }
    }

    @Test("內容壞掉的 pid 檔當成沒人佔")
    func takesOverBrokenFile() throws {
        try withTempDir { dir in
            let path = dir + "/judge.pid"
            try "???".write(toFile: path, atomically: true, encoding: .utf8)
            let lock = try PIDLock.acquire(path: path, pid: 9999, isAlive: { _ in true })
            #expect(PIDLock.readOwner(path: path) == 9999)
            lock.release()
        }
    }

    @Test("放掉鎖會刪掉 pid 檔")
    func releaseRemovesFile() throws {
        try withTempDir { dir in
            let path = dir + "/judge.pid"
            let lock = try PIDLock.acquire(path: path, pid: 4242, isAlive: { _ in true })
            lock.release()
            #expect(!FileManager.default.fileExists(atPath: path))
        }
    }

    @Test("鎖被別人接手之後，放掉時不會刪到對方的檔")
    func releaseKeepsOtherOwnersFile() throws {
        try withTempDir { dir in
            let path = dir + "/judge.pid"
            let lock = try PIDLock.acquire(path: path, pid: 4242, isAlive: { _ in true })
            // 模擬自己被 kill -9、別人接手之後，自己的清理才跑到
            try "9999\n".write(toFile: path, atomically: true, encoding: .utf8)
            lock.release()
            #expect(PIDLock.readOwner(path: path) == 9999)
        }
    }

    @Test("自己的程序算活著，不存在的 pid 算死的")
    func processExistsChecksRealProcesses() {
        #expect(PIDLock.processExists(ProcessInfo.processInfo.processIdentifier))
        // pid 0 是核心的排程器，不是能拿來當擁有者的程序
        #expect(!PIDLock.processExists(0))
    }
}
