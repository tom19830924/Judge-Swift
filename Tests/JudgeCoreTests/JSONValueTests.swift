import Foundation
import Testing

@testable import JudgeCore

@Suite("JSONValue")
struct JSONValueTests {
    @Test("字面值組出來的結構跟手寫 case 相同")
    func literals() {
        let value: JSONValue = [
            "type": "object",
            "count": 2,
            "ok": true,
            "ratio": 0.5,
            "items": ["a", "b"],
            "nothing": nil,
        ]
        #expect(value["type"] == .string("object"))
        #expect(value["count"] == .int(2))
        #expect(value["ok"] == .bool(true))
        #expect(value["ratio"] == .double(0.5))
        #expect(value["items"] == .array([.string("a"), .string("b")]))
        #expect(value["nothing"] == JSONValue.null)
        #expect(value["missing"] == nil)
    }

    @Test("編碼後再解碼會得到一樣的值")
    func roundTrip() throws {
        let original: JSONValue = [
            "name": "read_file",
            "input": ["path": "a.txt", "lines": [1, 2, 3]],
            "optional": nil,
        ]
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(decoded == original)
    }

    @Test("整數不會被解成浮點數")
    func intStaysInt() throws {
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"n":3}"#.utf8))
        #expect(decoded["n"] == .int(3))
        #expect(decoded["n"]?.intValue == 3)
    }

    @Test("取值的型別不符就回 nil")
    func accessors() {
        #expect(JSONValue.string("x").intValue == nil)
        #expect(JSONValue.int(1).stringValue == nil)
        #expect(JSONValue.int(1).doubleValue == 1)
        #expect(JSONValue.bool(false).boolValue == false)
        #expect(JSONValue.array([1]).arrayValue?.count == 1)
        #expect(JSONValue.null.objectValue == nil)
    }

    @Test("編碼出來的 JSON 文字符合預期")
    func encodedText() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(JSONValue.object(["b": .int(2), "a": .string("x")]))
        #expect(String(decoding: data, as: UTF8.self) == #"{"a":"x","b":2}"#)
    }
}
