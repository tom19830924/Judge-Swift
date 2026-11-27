import Foundation
import JudgeKit
import Testing

@testable import JudgeKit

@Suite("服務商與通訊軟體的註冊表")
struct RegistryTests {
    @Test("照 id 找得到服務商")
    func findsProvider() throws {
        #expect(try Registry.provider(id: "mixroute").displayName.contains("mixroute"))
        #expect(try Registry.provider(id: "anthropic").id == "anthropic")
    }

    @Test("照 id 找得到通訊軟體")
    func findsChannel() throws {
        #expect(try Registry.channel(id: "telegram").displayName == "Telegram")
    }

    @Test("找不到時列出可用的有哪些")
    func reportsAvailable() {
        do {
            _ = try Registry.provider(id: "nope")
            Issue.record("應該要丟錯")
        } catch let error as UnknownComponent {
            #expect(error.message.contains("mixroute"))
            #expect(error.message.contains("nope"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }

    @Test("每個定義的 id 不重複")
    func uniqueIds() {
        #expect(Set(Registry.providers.map(\.id)).count == Registry.providers.count)
        #expect(Set(Registry.channels.map(\.id)).count == Registry.channels.count)
    }

    @Test("照定義建得出模型用戶端")
    func createsModel() throws {
        let provider = try Registry.provider(id: "mixroute")
        let settings = try provider.fields.resolve(
            stored: ["model": "claude-test"], secrets: ["MIXROUTE_API_KEY": "K"], owner: "mixroute")
        #expect(try provider.create(settings).model == "claude-test")
    }

    @Test("照定義建得出通訊軟體")
    func createsChannel() throws {
        let channel = try Registry.channel(id: "telegram")
        let settings = try channel.fields.resolve(
            stored: ["allowedUserIds": "42,43"], secrets: ["TELEGRAM_BOT_TOKEN": "T"], owner: "Telegram")
        _ = try channel.create(settings, .silent)
    }

    @Test("白名單是空字串時報錯")
    func rejectsEmptyAllowList() throws {
        let channel = try Registry.channel(id: "telegram")
        let settings = try channel.fields.resolve(
            stored: ["allowedUserIds": " , "], secrets: ["TELEGRAM_BOT_TOKEN": "T"], owner: "Telegram")
        #expect(throws: MissingSettings.self) { _ = try channel.create(settings, .silent) }
    }
}
