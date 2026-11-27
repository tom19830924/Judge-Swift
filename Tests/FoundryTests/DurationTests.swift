import Foundry
import Testing

@Suite("時間長度文字")
struct DurationTests {
    @Test("秒數固定一位小數")
    func formatsSeconds() {
        #expect(Duration.milliseconds(2400).secondsText == "2.4s")
        #expect(Duration.seconds(4).secondsText == "4.0s")
    }

    @Test("不到十分之一秒顯示 0.0s")
    func formatsTinyDuration() {
        #expect(Duration.milliseconds(3).secondsText == "0.0s")
    }

    @Test("超過一分鐘還是以秒計")
    func formatsLongDuration() {
        #expect(Duration.seconds(90).secondsText == "90.0s")
    }
}
