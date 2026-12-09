import Foundation
import JudgeKit
import TestSupport
import Testing

@testable import JudgeKit

/// 實機的跨模型接力測試：用真的模型、假的 Telegram，跑 docs/tg-live-test.md 的 10 輪。
///
/// 會打真的 API、花真的錢，所以只有設了 JUDGE_LIVE=1 才跑，平常的 `swift test` 會跳過：
///
///     JUDGE_LIVE=1 swift test --filter LiveCrossTest
///     JUDGE_LIVE=1 JUDGE_LIVE_RUNS=3 swift test --filter LiveCrossTest   # 連跑 3 次
///     JUDGE_LIVE=1 JUDGE_LIVE_AGENT=judge-dev swift test --filter LiveCrossTest   # 用別的代理人資料夾
///
/// 設定檔一個服務商只記一個模型，所以這裡不讀 config.json 的模型：用代理人 .env 裡的 MIXROUTE_API_KEY，
/// 自己組出 mixroute 的三個模型（Claude、GPT、Gemini），`/providers 1`～`3` 就是在三個模型之間換。
///
/// 每次開頭會清掉 /tmp/mg、打 /new 開一段新對話，對話寫進代理人的 judge.db（chat_id 是 `live-test`），
/// 每輪的回覆和 log 印在終端機，跑完核對檔案內容。
/// 某一輪回「出錯了」就重送同一段話，最多 5 次，跟用戶在 Telegram 上手動重試一樣。
@Suite("LiveCrossTest")
struct LiveCrossTest {
    struct Round {
        var number: Int
        /// `/providers` 的號碼，nil 是沿用上一輪的服務商
        var model: Int?
        var text: String
    }

    // 模型編號照 judge-dev 的 config.json：1 = mixroute Claude、2 = mixroute GPT、3 = mixroute Gemini
    static let rounds: [Round] = [
        Round(
            number: 1, model: 3,
            text:
                "暗號是「紅狐73」，請記住，不要寫進任何檔案。"
                + "接著用 write_file 工具在 /tmp/mg/ 裡逐一建立兩個檔："
                + "a.txt 內容是 12，"
                + "b.txt 內容是 34（write_file 會自動建立資料夾，"
                + "不要用 run_command）。一次只建一個檔，"
                + "建好一個再建下一個。"),
        Round(
            number: 2, model: 1,
            text:
                "請在同一步裡同時呼叫兩次 read_file，"
                + "讀 /tmp/mg/a.txt 和 b.txt，"
                + "再用 write_file 把兩個數字的和寫進 /tmp/mg/c.txt。"),
        Round(
            number: 3, model: 3,
            text:
                "用 read_file 讀 /tmp/mg/c.txt，"
                + "核對它是不是 a 加 b。再算 c 的平方除以 17 的餘數，"
                + "寫出過程。"),
        Round(
            number: 4, model: nil,
            text:
                "請在同一步裡同時呼叫三次 read_file，"
                + "讀 /tmp/mg/a.txt、b.txt、c.txt，"
                + "不要用 run_command。"
                + "再用 write_file 把三個數字的和寫進 /tmp/mg/d.txt。"),
        Round(number: 5, model: 2, text: "這一輪不要用工具。憑前面的對話告訴我：暗號、c、d，還有第 3 輪算出的餘數。"),
        Round(
            number: 6, model: 3,
            text:
                "先用 read_file 讀 /tmp/mg/x.txt，"
                + "不要用 run_command。"
                + "然後用 ask 工具問我要不要把 a.txt 改成 100，"
                + "選項是「要」和「不要」。"),
        Round(number: 7, model: 1, text: "要"),
        Round(
            number: 8, model: 2,
            text:
                "用 ask 工具問我：要不要用 a、b、c 現在的值重算 d，"
                + "並寫回 /tmp/mg/d.txt？選項是「要」和「不要」。"),
        Round(number: 9, model: 3, text: "要"),
        Round(
            number: 10, model: 1,
            text:
                "這一輪不要用工具，憑前面的對話回答："
                + "暗號、a、b、c、d 現在各是多少，算 d 除以 7 的餘數，"
                + "再列出這段對話裡每一輪是做了什麼。"),
    ]

    /// 跑完應該有的檔案內容
    static let expectedFiles = ["a.txt": "100", "b.txt": "34", "c.txt": "46", "d.txt": "180"]
    static let folder = "/tmp/mg"
    static let maxAttempts = 5

    @Test(.enabled(if: ProcessInfo.processInfo.environment["JUDGE_LIVE"] == "1"))
    func run() async throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().path
        let agentName = ProcessInfo.processInfo.environment["JUDGE_LIVE_AGENT"] ?? "judge"
        let dir = repo + "/.judge/" + agentName
        let secrets = DotEnv.load(from: dir + "/.env")
        // 三個都是 mixroute：清單裡同一家出現三次，用 /providers 的號碼在三個模型之間換
        let models: [Config.ModelEntry] = [
            .init(model: "claude-opus-5", api: "anthropic", options: ["thinking": true, "effort": "high"]),
            .init(model: "gpt-6.1-sol", api: "openai", options: ["effort": "high"]),
            .init(model: "gemini-4-argon", api: "gemini"),
        ]
        let catalog = try ModelCatalog.build(
            providers: models.map {
                Config.Provider(id: "mixroute", baseURL: "https://api.mixroute.ai", model: $0)
            },
            secrets: secrets)
        let store = try await SessionStore(path: dir + "/judge.db", logger: .standard)
        let channel = FakeChannel()
        let agent = Agent(
            models: ModelSelection(catalog: catalog), channel: channel, store: store,
            tools: DefaultTools.all(
                workdir: repo, secretKeys: catalog.secretKeys, registry: ShellProcessRegistry()),
            maxSteps: Config.defaultMaxSteps, logger: .standard
        ) { SystemPrompt(identityPath: dir + "/IDENTITY.md", channelName: "Telegram").text }

        let chat = "live-test"
        func command(_ name: String, _ argument: String = "") async {
            await agent.handleMessage(
                IncomingMessage(
                    chatID: chat, userID: "1", text: "/\(name) \(argument)",
                    command: CommandInvocation(name: name, argument: argument)))
            await agent.drain()
        }

        let runs = Int(ProcessInfo.processInfo.environment["JUDGE_LIVE_RUNS"] ?? "") ?? 1
        var summary: [String] = []
        for run in 1...runs {
            try? FileManager.default.removeItem(atPath: Self.folder)
            await command("new")
            var retries: [String] = []
            for round in Self.rounds {
                print("\n========== 第 \(run) 次・第 \(round.number) 輪 ==========")
                if let model = round.model { await command("providers", String(model)) }
                for attempt in 1...Self.maxAttempts {
                    let before = await channel.sent.count
                    print(">>> 用戶（第 \(attempt) 次）：\(round.text)")
                    await agent.handleMessage(IncomingMessage(chatID: chat, userID: "1", text: round.text))
                    await agent.drain()
                    let replies = await channel.sent.dropFirst(before)
                    for reply in replies {
                        let buttons = reply.buttons.map(\.label)
                        print(
                            "<<< 回覆：\(reply.text)"
                                + (buttons.isEmpty ? "" : "　[按鈕：\(buttons.joined(separator: "、"))]"))
                    }
                    if !replies.contains(where: { $0.text.hasPrefix("出錯了") }) { break }
                    print("!!! 第 \(round.number) 輪失敗，重試")
                    retries.append("第 \(round.number) 輪")
                }
            }

            let files = Self.expectedFiles.keys.sorted().map { name -> String in
                let content = try? String(contentsOfFile: Self.folder + "/" + name, encoding: .utf8)
                let actual = content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "（沒有）"
                let mark = actual == Self.expectedFiles[name] ? "✓" : "✗ 應該是 \(Self.expectedFiles[name]!)"
                return "\(name)=\(actual) \(mark)"
            }
            let extra = FileManager.default.fileExists(atPath: Self.folder + "/x.txt") ? "，多了 x.txt ✗" : ""
            summary.append(
                "第 \(run) 次：\(files.joined(separator: "、"))\(extra)；重試："
                    + (retries.isEmpty ? "無" : retries.joined(separator: "、")))
        }
        print("\n========== 結果 ==========")
        summary.forEach { print($0) }
    }
}
