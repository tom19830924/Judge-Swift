# 交接

給下一個接手的代理人／人類看的現況筆記。開發規範看 AGENT.md，專案說明看 README.md。

更新時間：2026-11-27，對應 commit `5f656c2`（加上 ask 工具）。

## 現在到哪了

Swift 版已經可以實際跑：Telegram 收訊息 → Anthropic 風格的模型 → 工具迴圈 → 回覆。

已完成：

- 模組切好了：`Foundry` / `HTTPKit`（通用）、`AnthropicKit` / `TelegramKit`（SDK）、
  `JudgeKit`（Core / Adapters / Runtime / Tools）、`JudgeCLI`。
- 設定：`.judge/agents/<名稱>/` 的 `config.json` + `.env` + `IDENTITY.md`，`maxSteps` 可調。
- 對話迴圈 `Agent`：每個聊天室各自的歷史、同一聊天室排隊處理、「正在輸入中」、步數上限、
  `/new` 和 `/status` 兩個指令。
- 工具：讀檔、寫檔、改檔、跑指令、ask（Telegram inline 按鈕）。
- log 以一輪推論為單位，含時間、步數、token 用量、工具名稱與摘要。
- 測試 220 個左右全綠，lint 乾淨。

## 最後一步做了什麼

`5f656c2` 加了 ask 工具，已在 Telegram 真機實測過：按鈕會出現、按下去等同用戶傳出那段文字、
原訊息被改寫成「問題 → 選項」並移除按鈕。需要留意的點：

- 按鈕的 `callback_data` 直接放選項文字（無狀態、重啟後舊按鈕仍可按），
  所以選項有 64 bytes 上限、最多 6 個，超過直接報錯給模型。
- `Tool.endsTurn` 為 true 時，工具結果補進歷史後這一輪就結束，不再追問模型。
- 按下按鈕後會把原訊息改寫成「問題 → 選項」並移除按鈕。

日後這一塊出問題，優先看 `TelegramChannel.swift` 的 callback 處理和 `Agent.runTurn` 的
`endsTurn` 分支。

## 已知的缺口（還沒做，不是 bug）

照重要性排：

1. 對話沒有持久化，重啟就從頭開始（TS 版用 SQLite，見 `~/workspace/Judge/src/store.ts`）。
2. 沒有記憶（TS 版的 `MEMORY.md` + memory 工具，見 `src/memory.ts`）。
3. 沒有上下文上限的估算和提醒（TS 版 `src/context.ts`）。
4. 寫檔、跑指令沒有核准機制，目前全部直接執行。
5. 沒有 `/model` 換模型、沒有互動式 setup。
6. 歷史只有「最多 100 則、丟最舊」這種粗略的防爆，沒有壓縮摘要。

## 開工前

```
swift build
swift test
swift format lint --recursive --strict Sources Tests
```

實機測試前先確認沒有另一個實例在跑同一個 bot token，否則 Telegram 回 409。
