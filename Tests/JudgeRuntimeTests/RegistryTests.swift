import Foundation
import JudgeCore
import Testing

@testable import JudgeRuntime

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

@Suite("設定欄位")
struct SettingFieldTests {
    let fields = [
        SettingField(key: "API_KEY", label: "API key", secret: true),
        SettingField(key: "baseUrl", label: "API 網址", defaultValue: "https://x"),
        SettingField(key: "model", label: "模型"),
    ]

    @Test("機密從 .env 拿，其他從設定檔拿，缺的補預設值")
    func mergesSources() throws {
        let settings = try fields.resolve(
            stored: ["model": "m"], secrets: ["API_KEY": "K"], owner: "測試")
        #expect(settings == ["API_KEY": "K", "baseUrl": "https://x", "model": "m"])
    }

    @Test("設定檔的值蓋過預設值")
    func storedOverridesDefault() throws {
        let settings = try fields.resolve(
            stored: ["model": "m", "baseUrl": "https://y"], secrets: ["API_KEY": "K"], owner: "測試")
        #expect(settings["baseUrl"] == "https://y")
    }

    @Test("缺的欄位一次講完")
    func reportsAllMissing() {
        do {
            _ = try fields.resolve(stored: [:], secrets: [:], owner: "測試")
            Issue.record("應該要丟錯")
        } catch let error as MissingSettings {
            #expect(error.labels == ["API key", "模型"])
            #expect(error.message.contains("測試"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }

    @Test("空字串等於沒設定")
    func emptyIsMissing() {
        #expect(throws: MissingSettings.self) {
            _ = try fields.resolve(stored: ["model": ""], secrets: ["API_KEY": "K"], owner: "測試")
        }
    }

    @Test("機密不會從設定檔讀，避免寫在 config.json 也能動")
    func secretsOnlyFromEnv() {
        #expect(throws: MissingSettings.self) {
            _ = try fields.resolve(stored: ["API_KEY": "K", "model": "m"], secrets: [:], owner: "測試")
        }
    }

    @Test("requireSetting 取不到就報錯")
    func requiresSetting() throws {
        #expect(try requireSetting(["a": "1"], "a") == "1")
        #expect(throws: MissingSettings.self) { _ = try requireSetting([:], "a") }
    }
}
