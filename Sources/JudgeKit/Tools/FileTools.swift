import Foundation
import Foundry

/// 讀檔。路徑可以相對於工作目錄。
public struct ReadFileTool: Tool {
    let workdir: String

    public init(workdir: String) {
        self.workdir = workdir
    }

    public var spec: ToolSpec {
        ToolSpec(
            name: "read_file",
            description: "讀取文字檔內容。path 可以是相對於工作目錄的路徑。",
            inputSchema: ToolSpec.objectSchema(["path": "檔案路徑"]),
        )
    }

    public func summary(input: [String: JSONValue]) -> String? { input["path"]?.stringValue }
    /// 手機上只給一行，檔名就夠認出改的是哪個檔；路徑在終端機的 log 裡看得到
    public func briefSummary(input: [String: JSONValue]) -> String? {
        input["path"]?.stringValue?.lastPathSegment
    }

    public func run(input: [String: JSONValue], context: ToolContext) async throws -> String {
        let path = workdir.resolvingPath(try input.requireString("path"))
        do {
            return try String(contentsOfFile: path, encoding: .utf8).truncatedMiddle()
        } catch {
            throw ToolError.failed("讀不到 \(path)：\(error.localizedDescription)")
        }
    }
}

/// 整個覆寫一個檔案，資料夾不存在就建出來。
public struct WriteFileTool: Tool {
    let workdir: String

    public init(workdir: String) {
        self.workdir = workdir
    }

    public var spec: ToolSpec {
        ToolSpec(
            name: "write_file",
            description: "建立或整個覆寫檔案，會自動建立不存在的資料夾。只改一小段時請用 edit_file。",
            inputSchema: ToolSpec.objectSchema(["path": "檔案路徑", "content": "完整的檔案內容"]),
        )
    }

    public func summary(input: [String: JSONValue]) -> String? { input["path"]?.stringValue }
    /// 手機上只給一行，檔名就夠認出改的是哪個檔；路徑在終端機的 log 裡看得到
    public func briefSummary(input: [String: JSONValue]) -> String? {
        input["path"]?.stringValue?.lastPathSegment
    }

    public func run(input: [String: JSONValue], context: ToolContext) async throws -> String {
        let path = workdir.resolvingPath(try input.requireString("path"))
        let content = try input.requireString("content")
        do {
            try FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try content.write(toFile: path, atomically: true, encoding: .utf8)
        } catch {
            throw ToolError.failed("寫不進 \(path)：\(error.localizedDescription)")
        }
        return "已寫入 \(path)"
    }
}

/// 把檔案裡的一段文字換掉。要求只出現一次，避免改錯地方。
public struct EditFileTool: Tool {
    let workdir: String

    public init(workdir: String) {
        self.workdir = workdir
    }

    public var spec: ToolSpec {
        ToolSpec(
            name: "edit_file",
            description: "把檔案中的 old_text 換成 new_text。old_text 必須在檔案中剛好出現一次，包含空白和縮排都要完全一致。",
            inputSchema: ToolSpec.objectSchema([
                "path": "檔案路徑", "old_text": "要被取代的原文", "new_text": "取代後的內容",
            ]),
        )
    }

    public func summary(input: [String: JSONValue]) -> String? { input["path"]?.stringValue }
    /// 手機上只給一行，檔名就夠認出改的是哪個檔；路徑在終端機的 log 裡看得到
    public func briefSummary(input: [String: JSONValue]) -> String? {
        input["path"]?.stringValue?.lastPathSegment
    }

    public func run(input: [String: JSONValue], context: ToolContext) async throws -> String {
        let path = workdir.resolvingPath(try input.requireString("path"))
        let oldText = try input.requireString("old_text")
        let newText = try input.requireString("new_text")
        guard !oldText.isEmpty else {
            throw ToolError.invalidArgument(name: "old_text", reason: "不能是空字串")
        }

        let content: String
        do {
            content = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw ToolError.failed("讀不到 \(path)：\(error.localizedDescription)")
        }
        let parts = content.components(separatedBy: oldText)
        guard parts.count == 2 else {
            throw ToolError.failed("old_text 在檔案中出現 \(parts.count - 1) 次，必須剛好 1 次")
        }
        do {
            try parts.joined(separator: newText).write(toFile: path, atomically: true, encoding: .utf8)
        } catch {
            throw ToolError.failed("寫不進 \(path)：\(error.localizedDescription)")
        }
        return "已修改 \(path)"
    }
}

extension String {
    /// 把相對路徑接到這個資料夾底下；絕對路徑原樣保留。
    func resolvingPath(_ path: String) -> String {
        URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: self, isDirectory: true))
            .standardizedFileURL.path
    }
}
