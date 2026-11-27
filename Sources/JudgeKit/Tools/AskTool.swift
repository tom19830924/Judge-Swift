import Foundation
import Foundry

/// 問用戶一個問題，附上幾個可以直接按的選項。
///
/// 按下選項等同用戶把那段文字打出來傳送，所以這個工具跑完就結束這一輪推論（``endsTurn``），
/// 把球交還給用戶；回答會像一般訊息一樣進到下一輪。
public struct AskTool: Tool {
    /// 一次最多幾個選項。手機上一列一顆，太多會刷掉整個畫面。
    public static let maxOptions = 6
    /// 選項文字的長度上限。選項會原樣當成按鈕的回傳資料（Telegram 的上限是 64 bytes），
    /// 截斷會讓按下去收到的字跟按鈕上的不一樣，所以寧可報錯要模型改短。
    public static let maxOptionBytes = 64

    public init() {}

    public var spec: ToolSpec {
        ToolSpec(
            name: "ask",
            description:
                "問用戶一個問題，附上可以直接按的選項按鈕。按下選項等同用戶傳了那段文字。"
                + "問完就會停下來等用戶回答，所以這是一輪裡的最後一個動作。"
                + "最多 \(Self.maxOptions) 個選項，每個選項不超過 \(Self.maxOptionBytes) bytes（中文約 21 字）。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "text": ["type": "string", "description": "要問的問題"],
                    "options": [
                        "type": "array",
                        "description": .string("選項文字，最多 \(Self.maxOptions) 個"),
                        "items": ["type": "string"],
                    ],
                ],
                "required": ["text", "options"],
            ],
        )
    }

    public var endsTurn: Bool { true }

    /// log 顯示問了什麼，才看得出代理人停在哪個問題上
    public func summary(input: [String: JSONValue]) -> String? {
        input["text"]?.stringValue?.firstLine(max: 80)
    }

    public func run(input: [String: JSONValue], context: ToolContext) async throws -> String {
        let text = try input.requireString("text")
        let options = try Self.options(from: input)
        try await context.ask(text, options)
        return "已把問題和選項送給用戶，等他回答。"
    }

    /// 檢查選項：數量、長度、不能空。不合格就報錯回給模型，讓它改短或改少再問一次。
    static func options(from input: [String: JSONValue]) throws -> [String] {
        guard let raw = input["options"]?.arrayValue else {
            throw ToolError.invalidArgument(name: "options", reason: "必須是字串陣列")
        }
        let options = raw.compactMap(\.stringValue)
        guard options.count == raw.count else {
            throw ToolError.invalidArgument(name: "options", reason: "必須是字串陣列")
        }
        guard !options.isEmpty else {
            throw ToolError.invalidArgument(name: "options", reason: "至少要有一個選項")
        }
        guard options.count <= maxOptions else {
            throw ToolError.invalidArgument(name: "options", reason: "最多 \(maxOptions) 個")
        }
        if let tooLong = options.first(where: { $0.utf8.count > maxOptionBytes }) {
            throw ToolError.invalidArgument(
                name: "options", reason: "有一個太長了，每個不能超過 \(maxOptionBytes) bytes：\(tooLong)")
        }
        return options
    }
}
