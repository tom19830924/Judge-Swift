# AGENT.md

給在這個 repo 工作的 AI 代理人看的開發規範。人類也適用。

## 專案是什麼

Judge 是個人代理人程式：在 Telegram 跟它對話，它用大型語言模型回應。
替換身分（IDENTITY.md）就能組成不同用途的代理人。

從 TypeScript 版重寫成 Swift。舊版在 `~/workspace/Judge`，只當參考，不要改它。

## 動手前

- 切勿直接開始實作程式。動手寫任何程式碼之前，一定要先把打算怎麼做講給用戶聽，
  並且**用 ask 工具**問他要不要開始改，得到同意才動手。絕對不可以未經用戶同意改任何東西。
  用講的描述完方案就自顧自開工，不算問過——一定要是 ask 的那顆按鈕被按下去。
  用戶說「這個方向對」「同意」之類的話是在評論方案，不等於授權動手，仍然要 ask 一次。
  讀程式、查資料、提方案不受限制。
- 先看 `HANDOFF.md`：現況、還沒做的、不看就會改錯的理由。做完一段落也要順手更新它。
  它只記「現在是什麼樣子」，不是開發日誌——某件事當初為什麼那樣做，寫在 commit 訊息裡，
  不要往 HANDOFF 堆。
- 先讀懂再改。不確定需求就問，不要猜著做。
- 改動要小而完整：一次做一件事，做完能編譯、能測試、能 commit。
- 不要加沒被要求的功能。

## 模組邊界

依賴方向只能由下往上，不能反過來：

```
Foundry          只依賴 Foundation
  ↑
HTTPKit          只依賴 Foundry
  ↑
AnthropicKit / OpenAIKit / GeminiKit / TelegramKit    外部服務的 SDK，各自獨立
  ↑
JudgeKit         Core / Adapters / Runtime / Tools / Commands
  ↑
JudgeCLI         進入點
```

硬規則：

- `Foundry` 和 `HTTPKit` 不能出現任何 Judge 的概念（Message、Channel、Agent…）。
  它們要能整包搬去別的專案。
- `AnthropicKit`、`OpenAIKit`、`GeminiKit`、`TelegramKit` 是純 SDK，不能 import JudgeKit，不能實作 Judge 的協定。
  換掉 LLM 服務商時，SDK 不用改。
- 翻譯的工作全部在 `JudgeKit/Adapters/`：把 SDK 的型別轉成 Core 的型別、把服務商的錯誤
  翻成通用的 `ModelError`。
- `JudgeKit/Tools/` 裡的工具不能直接碰 `Channel`。要跟用戶互動（問問題、要核准）一律走
  `ToolContext`，工具本身不用認識通訊軟體。
- `JudgeCLI` 只有幾行，邏輯一律放 `JudgeKit`（library 才測得到）。

加一種新的模型 API 格式：

1. 寫獨立的 SDK target（不認識 Judge）
2. `JudgeKit/Adapters/` 加轉接器 + `ModelAPI` 定義。組歷史照 `docs/schema.md` 的規則：
   同一個 provider 加同一個模型的訊息用原文（`Message.rawBlocks`），其他用通用格式、別家的推理不送
3. `Registry.apis` 加一行

只是多一個閘道或模型的話，改設定檔就好。

加一個工具：在 `JudgeKit/Tools/` 實作 `Tool` 協定，再加進 `DefaultTools`。

加一個指令：在 `JudgeKit/Commands/` 實作 `ChatCommand` 協定，再加進 `CommandRouter.standard`。
指令名只能用 ASCII 英數和底線（Telegram 的規則）。

## 程式風格

遵守 Swift API Design Guidelines。

- 不要寫全域函式，行為放進型別：用 extension 或 computed property。
  例：`error.readableMessage`、`settings.require("key")`、`usage.summary`
- 縮寫統一大小寫：`baseURL`、`chatID`、`userID`，不要 `Url`、`Id`。
  但 config.json 和 .env 的 key 是對外契約，不要跟著改。
- 不要 `try!`、`as!`、force unwrap。
- 錯誤實作 `DescribedError`，提供給用戶看的 `message`。
- 可替換的東西用 protocol 並從外部注入（`HTTPTransport`、`Channel`、`ModelClient`、`Logger`），
  測試才能塞假的。
- 併發用 actor 和 Task cancellation，不要自己管 lock。

### 註解

- 用繁體中文。
- 寫「為什麼」，不要重複程式碼已經講清楚的事。
- 型別和 public API 用 `///`，解釋它的職責和使用時機。
- 不明顯的決定要留下理由，例如為什麼重試、為什麼這樣排順序。

好：
```swift
/// 快取斷點標在最後兩則用戶訊息：最後一則讓下一次請求讀得到整段對話，
/// 倒數第二則是上一次請求的結尾，確保這次一定命中上次寫入的快取。
```

壞：
```swift
/// 設定 model
self.model = model
```

## 測試

- 改了邏輯就要補或更新測試。
- 用 Swift Testing（`@Suite`、`@Test`、`#expect`），不要用 XCTest。
- 測試名稱用繁體中文描述行為，不是描述方法名。
  例：`@Test("白名單外的帳號被擋掉")`
- 一個來源檔對一個測試檔：`Sources/X/Foo.swift` → `Tests/XTests/FooTests.swift`。
- 碰網路、Telegram、模型 API 的一律用假物件（`TestSupport` 裡的 `FakeTransport`、
  `FakeChannel`、`FakeModel`），測試不准真的連線。
- 測試要注入 `Logger.silent`，不要污染輸出。

## 送出前

三個都要過：

```
swift build
swift test
swift format lint --recursive --strict Sources Tests
```

格式有問題就先跑：

```
swift format --in-place --recursive Sources Tests
```

然後 `git commit`，讓用戶可以回到上一版。
不要執行 `git push`。

commit 訊息用繁體中文，第一行講做了什麼，需要的話空一行後列細節。

## 不要碰

- `.env`（任何位置）：裡面是 API key 和 bot token，不要讀取、不要輸出內容。
- `.judge/`：代理人的身分、記憶和設定，屬於用戶的資料。
- `~/workspace/Judge`（TypeScript 版）：只讀來參考。

## 執行

```
swift run judge run <代理人名稱>
```

執行位置底下要有 `.judge/`，沒有就報錯，不會去別的地方找。

要實際連線測試前，先確認沒有別的實例在跑同一個 bot token，
否則 Telegram 會回 409（同一個 token 只能有一個 getUpdates）。
