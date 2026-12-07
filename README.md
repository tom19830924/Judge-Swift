# Judge（Swift 版）

個人代理人程式。在 Telegram 跟它對話，它用大型語言模型回應。
替換身分（IDENTITY.md）就能組成不同用途的代理人。

對話時它可以用工具：讀檔、寫檔、改檔、在工作目錄跑 bash 指令。
工作目錄就是啟動 `judge` 的那個資料夾。

對話紀錄存在 SQLite，重啟會接回上次那段。`/new` 開新的一段，`/resume` 切回舊的。

## 跑起來

```
swift run judge <代理人名稱>
```

執行位置底下要有 `.judge/agents/<代理人名稱>/`，裡面放：

- `config.json` — 用哪個服務商和通訊軟體
- `.env` — API key、bot token（不要進版控）
- `IDENTITY.md` — 代理人的身分、人格、規則（可選）
- `judge.db` — 對話紀錄，自動建立（不要進版控）
- `judge.pid` — 執行中才有，防止同一個代理人同時跑兩個（不要進版控）

`config.json` 範例：

```json
{
  "provider": { "id": "mixroute", "settings": { "model": "claude-opus-5" } },
  "channel": { "id": "telegram", "settings": { "allowedUserIds": "123456789" } },
  "maxSteps": 30
}
```

`maxSteps` 是一則訊息最多做幾輪推論（每輪可以呼叫工具），可以不寫，預設 30。

## 指令

- `/new` — 開新的一段對話，舊的留著
- `/resume` — 列出最近 10 段，按按鈕切過去；也可以打 `/resume 2`
- `/status` — 目前用哪個模型、在哪一段對話

## 模組

通用元件，跟 Judge 無關，整包搬去別的專案也能用：

- `Foundry` — 錯誤描述、log、文字處理、任意 JSON
- `HTTPKit` — HTTP 請求、重試、JSON 編解碼
- `SQLiteKit` — SQLite 的薄包裝，用系統內建的 libsqlite3

外部服務的 SDK，各自獨立，不知道 Judge 的存在：

- `AnthropicKit` — Anthropic Messages API
- `TelegramKit` — Telegram Bot API

Judge 本體：

- `JudgeKit`
  - `Core/` — 與服務商、通訊軟體無關的型別和協定
  - `Adapters/` — 把外部 SDK 接到 Core 的協定上
  - `Runtime/` — 設定、組裝、對話迴圈、對話紀錄
  - `Tools/` — 模型可以呼叫的工具
- `JudgeCLI` — 進入點，產生 `judge` 指令

加一個新的模型服務商：寫一個獨立的 SDK，在 `Adapters/` 加轉接器和 `ProviderDefinition`，再登記到 `Registry`。

加一個工具：在 `Tools/` 實作 `Tool` 協定，再加進 `DefaultTools`。工具不直接碰 `Channel`，
要跟用戶互動一律透過 `ToolContext`。

## 開發

```
swift build
swift test
swift format lint --recursive --strict Sources Tests
```

格式設定在 `.swift-format`：4 空白縮排、行長 110。
送出前跑一次 `swift format --in-place --recursive Sources Tests`。
