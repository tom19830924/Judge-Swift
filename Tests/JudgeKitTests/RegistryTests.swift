import Foundation
import JudgeKit
import Testing

@testable import JudgeKit

@Suite("服務商與通訊軟體的註冊表")
struct RegistryTests {
    @Test("照 id 找得到模型 API 格式")
    func findsAPI() throws {
        #expect(try Registry.api(id: "anthropic").id == "anthropic")
    }

    @Test("照 id 找得到通訊軟體")
    func findsChannel() throws {
        #expect(try Registry.channel(id: "telegram").displayName == "Telegram")
    }

    @Test("找不到時列出可用的有哪些")
    func reportsAvailable() {
        do {
            _ = try Registry.api(id: "nope")
            Issue.record("應該要丟錯")
        } catch let error as UnknownComponent {
            #expect(error.message.contains("anthropic"))
            #expect(error.message.contains("nope"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }

    @Test("保留的 api 名稱講清楚是還不支援，不是打錯字")
    func reportsReservedAPI() {
        do {
            _ = try Registry.api(id: "openai-compatible")
            Issue.record("應該要丟錯")
        } catch let error as RuntimeError {
            #expect(error.message.contains("還不支援"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }

    @Test("每個定義的 id 不重複")
    func uniqueIds() {
        #expect(Set(Registry.apis.map(\.id)).count == Registry.apis.count)
        #expect(Set(Registry.channels.map(\.id)).count == Registry.channels.count)
    }

    @Test("照定義建得出模型用戶端，標上 provider id")
    func createsModel() throws {
        let client = try Registry.api(id: "anthropic").create(
            ModelEndpoint(provider: "mixroute", baseURL: "https://x", apiKey: "K", model: "claude-test"))
        #expect(client.model == "claude-test")
        #expect(client.provider == "mixroute")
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
