import Foundation
import Testing

@testable import JudgeKit

@Suite("設定檔")
struct ConfigTests {
    func withTempDir(_ body: (String) throws -> Void) rethrows {
        let dir = NSTemporaryDirectory() + "judge-test-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try body(dir)
    }

    @Test("讀得出 provider 和 channel 設定")
    func loadsConfig() throws {
        try withTempDir { dir in
            let path = dir + "/config.json"
            try
                #"{"provider":{"id":"mixroute","settings":{"model":"m"}},"channel":{"id":"telegram","settings":{"allowedUserIds":"1"}}}"#
                .write(toFile: path, atomically: true, encoding: .utf8)
            let config = try Config.load(from: path)
            #expect(config.provider.id == "mixroute")
            #expect(config.provider.settings["model"] == "m")
            #expect(config.channel.settings["allowedUserIds"] == "1")
        }
    }

    @Test("寫出去再讀回來內容一樣")
    func roundTrip() throws {
        try withTempDir { dir in
            let path = dir + "/config.json"
            let config = Config(
                provider: .init(id: "mixroute", settings: ["model": "m"]),
                channel: .init(id: "telegram", settings: ["allowedUserIds": "1"]))
            try config.save(to: path)
            #expect(try Config.load(from: path) == config)
        }
    }

    @Test("沒寫 maxSteps 就用預設值")
    func defaultsMaxSteps() throws {
        try withTempDir { dir in
            let path = dir + "/config.json"
            try #"{"provider":{"id":"mixroute","settings":{}},"channel":{"id":"telegram","settings":{}}}"#
                .write(toFile: path, atomically: true, encoding: .utf8)
            let config = try Config.load(from: path)
            #expect(config.maxSteps == nil)
            #expect(config.steps == Config.defaultMaxSteps)
        }
    }

    @Test("寫了 maxSteps 就用設定的值")
    func readsMaxSteps() throws {
        try withTempDir { dir in
            let path = dir + "/config.json"
            try
                #"{"provider":{"id":"mixroute","settings":{}},"channel":{"id":"telegram","settings":{}},"maxSteps":80}"#
                .write(toFile: path, atomically: true, encoding: .utf8)
            #expect(try Config.load(from: path).steps == 80)
        }
    }

    @Test("maxSteps 不是正整數就報錯，不要默默用預設值")
    func rejectsBadMaxSteps() throws {
        try withTempDir { dir in
            let path = dir + "/config.json"
            try
                #"{"provider":{"id":"mixroute","settings":{}},"channel":{"id":"telegram","settings":{}},"maxSteps":0}"#
                .write(toFile: path, atomically: true, encoding: .utf8)
            do {
                _ = try Config.load(from: path)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect("\(error)".contains("maxSteps"))
            }
        }
    }

    @Test("檔案不存在或格式壞掉時訊息講清楚哪個檔")
    func reportsBadConfig() throws {
        try withTempDir { dir in
            #expect(throws: RuntimeError.self) { try Config.load(from: dir + "/nope.json") }
            let path = dir + "/config.json"
            try "{".write(toFile: path, atomically: true, encoding: .utf8)
            do {
                _ = try Config.load(from: path)
                Issue.record("應該要丟錯")
            } catch let error as RuntimeError {
                #expect("\(error)".contains("config.json"))
            }
        }
    }
}
