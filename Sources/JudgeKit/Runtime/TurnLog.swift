import Foundation
import Foundry

/// 一輪推論的統計。中途出錯也要印結束那行，所以用 inout 讓呼叫端拿得到已經累積的數字。
struct TurnStats {
    /// 已經完成的步數（送出並收到回應才算）
    var steps = 0
    /// 整輪新算的 token：輸入扣掉快取命中，再加上輸出
    var newTokens = 0

    mutating func record(_ usage: Usage?) {
        steps += 1
        newTokens += usage?.uncachedTokens ?? 0
    }
}

/// 一輪推論的 log 格式。一輪是「用戶發一則訊息 → 中間多次請求模型、跑工具 → 回覆用戶」，
/// 其中每一次請求模型叫一步（step）。
///
/// 欄位寬度固定，連續幾行才會垂直對齊，掃一眼就看得出 token 和工具的變化。
struct TurnLog {
    let logger: Logger
    let chatID: String

    /// 工具名稱欄的寬度，讓後面的路徑或指令切齊在同一欄
    static let toolNameWidth = 12

    func start() {
        write("▶ 推論開始")
    }

    /// 送出請求。歷史則數會隨著工具來回增加，看得出上下文在長大。
    func request(step: Int, historyCount: Int) {
        write("→ 步驟 \(stepText(step))  送出  歷史 \(historyCount) 則")
    }

    /// 收到回應。耗時是這一步送出到收到的時間，不含工具執行。
    /// 要跑幾個工具不寫在這裡：底下的工具行數就看得出來。
    func response(step: Int, elapsed: Duration, usage: Usage?) {
        var line = "← 步驟 \(stepText(step))  回應  \(elapsed.secondsText.paddedLeft(to: 6))"
        if let usage { line += "  \(usage.summary)" }
        write(line)
    }

    /// 這一步的推理摘要。只記開頭：推理可以很長，log 是用來掃的，不是用來讀的。
    func reasoning(_ text: String) {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard !flat.isEmpty else { return }
        write("    推理  \(flat.prefix(Self.reasoningWidth))\(flat.count > Self.reasoningWidth ? "…" : "")")
    }

    /// 推理摘要印幾個字
    static let reasoningWidth = 80

    /// 這一步要跑的工具。summary 由工具自己提供（讀哪個檔、跑哪個指令）。
    func tool(name: String, summary: String?) {
        // 沒有細節就不補寬度，免得留下看不見的尾端空白
        guard let summary else { return write("    工具  \(name)") }
        write("    工具  \(name.paddedRight(to: Self.toolNameWidth))  \(summary)")
    }

    /// 一輪結束。newTokens 是整輪新算的量（扣掉快取命中），用來看這輪花了多少。
    func finish(steps: Int, elapsed: Duration, newTokens: Int) {
        write("◀ 推論結束  \(steps) 步  \(elapsed.secondsText)  新 \(newTokens)")
    }

    /// 中途失敗也要收尾，不然 log 看起來像斷在半路
    func finish(steps: Int, elapsed: Duration, error: String) {
        write("◀ 推論結束  \(steps) 步  \(elapsed.secondsText)  出錯：\(error)")
    }

    /// 步數對齊到兩位，超過十步時前面幾行才不會跟著位移
    private func stepText(_ step: Int) -> String { "\(step)".paddedLeft(to: 2) }

    private func write(_ line: String) { logger.log(tag: chatID, line) }
}
