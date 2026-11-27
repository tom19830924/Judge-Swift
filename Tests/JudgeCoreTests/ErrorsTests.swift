import Foundation
import Testing

@testable import JudgeCore

@Suite("錯誤描述")
struct ErrorsTests {
    struct Custom: DescribedError {
        var message: String
    }

    enum Plain: Error {
        case boom
    }

    @Test("有描述的錯誤用自己的說明")
    func usesDescribedMessage() {
        #expect(errorMessage(Custom(message: "壞掉了")) == "壞掉了")
    }

    @Test("沒描述的錯誤退回預設字串")
    func fallsBackForPlainError() {
        #expect(errorMessage(Plain.boom) == "boom")
    }

    @Test("URLError 用系統的本地化說明")
    func describesURLError() {
        let error = URLError(.notConnectedToInternet)
        #expect(errorMessage(error) == error.localizedDescription)
    }

    @Test("上下文超長的說明帶上原始細節")
    func describesContextTooLong() {
        let error = ModelError.contextTooLong(detail: "prompt is too long")
        #expect(error.message.contains("上下文上限"))
        #expect(error.message.contains("prompt is too long"))
        #expect(errorMessage(error) == error.message)
    }

    @Test("回應格式錯誤的說明")
    func describesInvalidResponse() {
        #expect(ModelError.invalidResponse(detail: "缺 content").message.contains("缺 content"))
    }
}
