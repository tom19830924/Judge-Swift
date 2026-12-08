import Foundation
import Foundry

/// 把 Responses API 的串流（server-sent events）組回一個完整的回覆。
///
/// 不邊收邊用：等整段收完才組。完整的項目要從 `response.output_item.done` 收：
/// ChatGPT 訂閱的端點最後的 `response.completed` 裡，`output` 可能是空的或根本沒有
/// （Hermes 的實作就是因為這樣改成自己組）。`response.completed` 只拿狀態和用量。
enum OpenAIStream {
    static func response(from body: Data) throws -> OpenAIResponse {
        var items: [(index: Int, item: JSONValue)] = []
        var final: [String: JSONValue]?
        for event in events(in: String(decoding: body, as: UTF8.self)) {
            switch event["type"]?.stringValue {
            case "response.output_item.done":
                guard let item = event["item"] else { continue }
                items.append((event["output_index"]?.intValue ?? items.count, item))
            case "response.completed", "response.incomplete":
                final = event["response"]?.objectValue
            case "response.failed":
                throw OpenAIError.streamFailed(
                    detail: errorMessage(event["response"]?["error"]) ?? "\(event)")
            case "error":
                throw OpenAIError.streamFailed(detail: errorMessage(event) ?? "\(event)")
            default:
                continue
            }
        }
        guard var response = final else {
            throw OpenAIError.streamFailed(detail: "串流在回覆完成之前就結束了")
        }
        if !items.isEmpty {
            let fromFinal = response["output"]?.arrayValue ?? []
            response["output"] = .array(
                items.sorted { $0.index < $1.index }.map { backfilled($0.item, from: fromFinal) })
        }
        return try JSONValue.object(response).decode(as: OpenAIResponse.self)
    }

    /// 推理的加密內容有時只出現在最後的 `response.completed` 裡（pi 的實作有記錄這個情況），
    /// 項目完成的事件裡沒有的話，從那裡補回來
    static func backfilled(_ item: JSONValue, from final: [JSONValue]) -> JSONValue {
        guard var object = item.objectValue, object["type"] == "reasoning",
            object["encrypted_content"] == nil,
            let id = object["id"],
            let encrypted = final.first(where: { $0["id"] == id })?["encrypted_content"]
        else { return item }
        object["encrypted_content"] = encrypted
        return .object(object)
    }

    /// 一個事件可能有好幾行 `data:`，空行代表事件結束
    static func events(in text: String) -> [JSONValue] {
        var events: [JSONValue] = []
        var data: [String] = []
        func flush() {
            defer { data = [] }
            let payload = data.joined(separator: "\n")
            guard !payload.isEmpty, payload != "[DONE]",
                let value = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8))
            else { return }
            events.append(value)
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = line.hasSuffix("\r") ? line.dropLast() : line
            if line.isEmpty {
                flush()
            } else if line.hasPrefix("data:") {
                data.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            }
        }
        flush()
        return events
    }

    static func errorMessage(_ error: JSONValue?) -> String? {
        error?["message"]?.stringValue ?? error?["error"]?["message"]?.stringValue
    }
}
