import Foundation
import Foundry
import Testing

@Suite("錯誤描述")
struct DescribedErrorTests {
    struct Custom: DescribedError {
        var message: String
    }

    enum Plain: Error {
        case boom
    }

    @Test("有描述的錯誤用自己的說明")
    func usesDescribedMessage() {
        #expect((Custom(message: "壞掉了")).readableMessage == "壞掉了")
    }

    @Test("沒描述的錯誤退回預設字串")
    func fallsBackForPlainError() {
        #expect((Plain.boom).readableMessage == "boom")
    }
}
