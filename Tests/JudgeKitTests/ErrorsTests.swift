import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("模型錯誤")
struct ErrorsTests {
    @Test("上下文超長的說明帶上原始細節")
    func describesContextTooLong() {
        let error = ModelError.contextTooLong(detail: "prompt is too long")
        #expect(error.message.contains("上下文上限"))
        #expect(error.message.contains("prompt is too long"))
        #expect(error.readableMessage == error.message)
    }

    @Test("回應格式錯誤的說明")
    func describesInvalidResponse() {
        #expect(ModelError.invalidResponse(detail: "缺 content").message.contains("缺 content"))
    }

    @Test("URLError 用系統的本地化說明")
    func describesURLError() {
        let error = URLError(.notConnectedToInternet)
        #expect(error.readableMessage == error.localizedDescription)
    }
}
