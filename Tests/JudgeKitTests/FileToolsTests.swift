import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("檔案工具")
struct FileToolsTests {
    /// 每個測試用自己的暫存資料夾，測完刪掉
    func withTempDir(_ body: (String) async throws -> Void) async throws {
        let dir = NSTemporaryDirectory() + "judge-tools-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try await body(dir)
    }

    let context = ToolContext(chatID: "1", logger: .silent)

    @Test("寫檔會自動建資料夾，讀檔讀得回來")
    func writesAndReads() async throws {
        try await withTempDir { dir in
            let write = WriteFileTool(workdir: dir)
            let output = try await write.run(
                input: ["path": "sub/a.txt", "content": "哈囉"], context: context)
            #expect(output.contains("已寫入"))

            let read = ReadFileTool(workdir: dir)
            #expect(try await read.run(input: ["path": "sub/a.txt"], context: context) == "哈囉")
        }
    }

    @Test("絕對路徑照用，不會接到工作目錄底下")
    func acceptsAbsolutePath() async throws {
        try await withTempDir { dir in
            let path = dir + "/abs.txt"
            _ = try await WriteFileTool(workdir: "/nowhere").run(
                input: ["path": .string(path), "content": "x"], context: context)
            #expect(FileManager.default.fileExists(atPath: path))
        }
    }

    @Test("讀不存在的檔會報錯，訊息帶上路徑")
    func readMissingFile() async throws {
        try await withTempDir { dir in
            let read = ReadFileTool(workdir: dir)
            do {
                _ = try await read.run(input: ["path": "nope.txt"], context: context)
                Issue.record("應該要丟錯")
            } catch {
                #expect(error.readableMessage.contains("nope.txt"))
            }
        }
    }

    @Test("讀太長的檔會截斷中間")
    func truncatesLongFile() async throws {
        try await withTempDir { dir in
            let long = String(repeating: "字", count: 40_000)
            try long.write(toFile: dir + "/long.txt", atomically: true, encoding: .utf8)
            let output = try await ReadFileTool(workdir: dir).run(
                input: ["path": "long.txt"], context: context)
            #expect(output.contains("省略"))
            #expect(output.count < long.count)
        }
    }

    @Test("edit_file 換掉唯一出現的那一段")
    func editsOnce() async throws {
        try await withTempDir { dir in
            try "一二三".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
            let output = try await EditFileTool(workdir: dir).run(
                input: ["path": "a.txt", "old_text": "二", "new_text": "貳"], context: context)
            #expect(output.contains("已修改"))
            #expect(try String(contentsOfFile: dir + "/a.txt", encoding: .utf8) == "一貳三")
        }
    }

    @Test("old_text 不是剛好出現一次就拒絕，檔案不動")
    func refusesAmbiguousEdit() async throws {
        try await withTempDir { dir in
            try "一一".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
            let edit = EditFileTool(workdir: dir)
            for oldText in ["一", "二"] {
                do {
                    _ = try await edit.run(
                        input: ["path": "a.txt", "old_text": .string(oldText), "new_text": "X"],
                        context: context)
                    Issue.record("應該要丟錯")
                } catch {
                    #expect(error.readableMessage.contains("必須剛好 1 次"))
                }
            }
            #expect(try String(contentsOfFile: dir + "/a.txt", encoding: .utf8) == "一一")
        }
    }

    @Test("old_text 不能是空字串")
    func refusesEmptyOldText() async throws {
        try await withTempDir { dir in
            try "一".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
            await #expect(throws: ToolError.self) {
                try await EditFileTool(workdir: dir).run(
                    input: ["path": "a.txt", "old_text": "", "new_text": "X"], context: context)
            }
        }
    }

    @Test("三個工具的名稱和必填參數")
    func describesSpecs() {
        let specs = [
            ReadFileTool(workdir: "/tmp").spec, WriteFileTool(workdir: "/tmp").spec,
            EditFileTool(workdir: "/tmp").spec,
        ]
        #expect(specs.map(\.name) == ["read_file", "write_file", "edit_file"])
        #expect(specs[2].inputSchema["required"] == ["path", "old_text", "new_text"])
    }

    @Test("log 顯示完整路徑，手機上只顯示檔名")
    func summarizesPath() {
        let input: [String: JSONValue] = ["path": "Sources/JudgeKit/Runtime/Agent.swift"]
        let tools: [any Tool] = [
            ReadFileTool(workdir: "/tmp"), WriteFileTool(workdir: "/tmp"), EditFileTool(workdir: "/tmp"),
        ]
        for tool in tools {
            #expect(tool.summary(input: input) == "Sources/JudgeKit/Runtime/Agent.swift")
            #expect(tool.briefSummary(input: input) == "Agent.swift")
            #expect(tool.briefSummary(input: [:]) == nil)
        }
    }
}
