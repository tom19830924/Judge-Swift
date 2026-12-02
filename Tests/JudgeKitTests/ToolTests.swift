import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("工具的共用型別")
struct ToolSpecTests {
    @Test("字串參數的 schema 都是必填")
    func buildsObjectSchema() {
        let schema = ToolSpec.objectSchema(["path": "檔案路徑", "content": "內容"])
        #expect(schema["type"]?.stringValue == "object")
        #expect(schema["properties"]?["path"]?["description"]?.stringValue == "檔案路徑")
        #expect(schema["properties"]?["content"]?["type"]?.stringValue == "string")
        // required 照參數順序，模型讀起來才跟說明一致
        #expect(schema["required"] == ["path", "content"])
    }

    @Test("必填字串參數缺了或型別不對就報錯")
    func requiresString() throws {
        let input: [String: JSONValue] = ["path": "a.txt", "count": 3]
        #expect(try input.requireString("path") == "a.txt")
        #expect(throws: ToolError.self) { try input.requireString("count") }
        #expect(throws: ToolError.self) { try input.requireString("missing") }
    }

    @Test("選填數字沒給就用預設值，型別不對就報錯")
    func readsOptionalInt() throws {
        #expect(try ["n": JSONValue.int(5)].optionalInt("n", default: 1) == 5)
        #expect(try ["n": JSONValue.double(5.0)].optionalInt("n", default: 1) == 5)
        #expect(try [:].optionalInt("n", default: 1) == 1)
        #expect(try ["n": JSONValue.null].optionalInt("n", default: 1) == 1)
        #expect(throws: ToolError.self) { try ["n": JSONValue.string("x")].optionalInt("n", default: 1) }
    }

    @Test("錯誤訊息講得出是哪個工具、哪個參數")
    func describesErrors() {
        #expect(ToolError.unknownTool(name: "nope").message.contains("nope"))
        #expect(ToolError.invalidArgument(name: "path", reason: "必須是字串").message == "參數 path 必須是字串")
        #expect(ToolError.failed("壞了").message == "壞了")
    }

    @Test("沒另外實作時，短摘要就是 log 用的那一份")
    func fallsBackToSummary() {
        struct Plain: Tool {
            var spec = ToolSpec(name: "plain", description: "", inputSchema: [:])
            func summary(input: [String: JSONValue]) -> String? { "細節" }
            func run(input: [String: JSONValue], context: ToolContext) async throws -> String { "" }
        }
        #expect(Plain().briefSummary(input: [:]) == "細節")
    }
}
