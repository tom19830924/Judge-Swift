import Foundation
import Foundry

/// 這次送進去多少、其中多少從快取讀、多少寫入快取。
/// 「未快取」是這次第一次送、也沒寫進快取的部分；
/// 「新」是這次實際新算的量（輸入扣掉快取讀，再加上輸出），用來看快取有沒有在省錢。
public func usageText(_ usage: Usage) -> String {
    let fresh = usage.inputTokens - usage.cacheReadTokens - usage.cacheWriteTokens
    let uncached = usage.inputTokens - usage.cacheReadTokens + usage.outputTokens
    return
        "用量：輸入 \(usage.inputTokens)（快取讀 \(usage.cacheReadTokens)、寫 \(usage.cacheWriteTokens)、未快取 \(fresh)），"
        + "輸出 \(usage.outputTokens)，新 \(uncached)"
}
