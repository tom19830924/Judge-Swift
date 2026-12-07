import Foundation
import Foundry
import Testing

@testable import JudgeKit

@Suite("設定欄位")
struct SettingFieldTests {
    let fields = [
        SettingField(key: "API_KEY", label: "API key", secret: true),
        SettingField(key: "baseURL", label: "API 網址", defaultValue: "https://x"),
        SettingField(key: "model", label: "模型"),
    ]

    @Test("機密從 .env 拿，其他從設定檔拿，缺的補預設值")
    func mergesSources() throws {
        let settings = try fields.resolve(
            stored: ["model": "m"], secrets: ["API_KEY": "K"], owner: "測試")
        #expect(settings == ["API_KEY": "K", "baseURL": "https://x", "model": "m"])
    }

    @Test("設定檔的值蓋過預設值")
    func storedOverridesDefault() throws {
        let settings = try fields.resolve(
            stored: ["model": "m", "baseURL": "https://y"], secrets: ["API_KEY": "K"], owner: "測試")
        #expect(settings["baseURL"] == "https://y")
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

    @Test("require 取不到就報錯")
    func requiresSetting() throws {
        #expect(try ["a": "1"].require("a") == "1")
        #expect(throws: MissingSettings.self) { _ = try Settings().require("a") }
        // 不是字串也算取不到
        #expect(throws: MissingSettings.self) { _ = try ["a": 1].require("a") }
    }

    @Test("選填欄位沒寫不算缺，寫了就照原本的 JSON 型別帶過去")
    func optionalFields() throws {
        let fields = self.fields + [SettingField(key: "thinking", label: "推理", required: false)]
        let bare = try fields.resolve(stored: ["model": "m"], secrets: ["API_KEY": "K"], owner: "測試")
        #expect(bare["thinking"] == nil)
        let set = try fields.resolve(
            stored: ["model": "m", "thinking": false], secrets: ["API_KEY": "K"], owner: "測試")
        #expect(set["thinking"] == false)
    }

    @Test("設定檔有清單外的 key 就報錯，一次列完")
    func rejectsUnknownKeys() {
        do {
            _ = try fields.resolve(
                stored: ["model": "m", "modle": "x", "thinkng": true], secrets: ["API_KEY": "K"],
                owner: "測試")
            Issue.record("應該要丟錯")
        } catch let error as UnknownSettings {
            #expect(error.keys == ["modle", "thinkng"])
            #expect(error.message.contains("測試"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }

    @Test("解成結構時缺欄位或型別不對，都講出是哪個欄位")
    func decodeReportsField() {
        struct Options: Decodable {
            var name: String
            var enabled: Bool
        }
        #expect(throws: MissingSettings.self) {
            _ = try ["enabled": true].decode(Options.self, owner: "測試")
        }
        do {
            _ = try ["name": "n", "enabled": "yes"].decode(Options.self, owner: "測試")
            Issue.record("應該要丟錯")
        } catch let error as InvalidSetting {
            #expect(error.key == "enabled")
            #expect(error.message.contains("true 或 false"))
        } catch {
            Issue.record("錯誤型別不對：\(error)")
        }
    }
}
