# 交接

給下一個接手的代理人／人類看的現況筆記。開發規範看 AGENT.md，專案說明看 README.md。

更新時間：2026-12-01，對應 commit `023114a`（對話改用 session）。

## 現在到哪了

Swift 版已經可以實際跑：Telegram 收訊息 → Anthropic 風格的模型 → 工具迴圈 → 回覆，
對話存在 SQLite，重啟接得回來。

已完成：

- 模組切好了：`Foundry` / `HTTPKit` / `SQLiteKit`（通用）、`AnthropicKit` / `TelegramKit`（SDK）、
  `JudgeKit`（Core / Adapters / Runtime / Tools）、`JudgeCLI`。
- 設定：`.judge/agents/<名稱>/` 的 `config.json` + `.env` + `IDENTITY.md` + `judge.db`，`maxSteps` 可調。
- 對話迴圈 `Agent`：每個聊天室一段進行中的對話、同一聊天室排隊處理、「正在輸入中」、步數上限。
- 對話紀錄 `SessionStore`：一個聊天室多段對話，訊息即時寫入，讀回來會修復成 API 接受的形狀。
- 指令：`/new`、`/resume`（按鈕或編號）、`/status`。
- 工具：讀檔、寫檔、改檔、跑指令、ask（Telegram inline 按鈕）。
- log 以一輪推論為單位，含時間、步數、token 用量、工具名稱與摘要。
- 測試 260 個左右全綠，lint 乾淨。

## 最後一步做了什麼

`023114a` 把記憶體裡的歷史換成 SQLite 的 session，分三個 commit：

1. `6062e00` 按鈕拆成 `ChoiceButton`（label / payload）：清單類選項要顯示完整標題，
   但 Telegram 的 callback_data 只有 64 bytes，所以按下去送出的是 `/resume 2`。
2. `6e84383` `SQLiteKit`：用系統內建的 libsqlite3，不裝套件。包成 actor 序列化存取。
   連線指標放在獨立的 `Connection` class，因為 actor 的 deinit 不能碰隔離狀態。
   `transaction` 收的是敘述陣列而不是閉包，避免呼叫端的程式跨進 actor 讓交易涵蓋到別人的敘述。
3. `f95723a` `SessionStore`：sessions + messages 兩張表。`repaired(_:)` 會合併連續的用戶訊息、
   補上缺結果的工具呼叫（「（執行中斷，沒有結果）」）。
4. `023114a` `Agent` 接上 store，加 `/new`、`/resume`、`restoreAll()`。

需要留意的點：

- 「100 則就丟最舊」拿掉了，現在完全不裁切。上下文會一直長，爆了會收到 `contextTooLong`。
  這是刻意的，用戶說之後再處理。
- 一輪出錯時不再丟棄整輪，改成呼叫 `repairHistory` 把半截的工具呼叫補成「中斷」。
- 連續的用戶訊息在記憶體裡合併成一則，資料庫分開存，讀回來時再合併。

## 已知的缺口（還沒做，不是 bug）

照重要性排：

1. 上下文沒有任何控制：不以 token 計、不壓縮、不警告快滿。
   建議先做「按 token 計 + 舊工具結果降級」，再考慮摘要。TS 版見 `~/workspace/Judge/src/context.ts`。
2. 推論期間沒有進度回報，只有「正在輸入中」。一輪跑十幾步時用戶會以為當機（實測等了 4 分鐘）。
3. 沒有串流回應，首字要等整個回應產生完。
4. 沒有記憶（TS 版的 `MEMORY.md` + memory 工具，見 `src/memory.ts`）。
5. 寫檔、跑指令沒有核准機制，目前全部直接執行。
6. 沒有 `/model` 換模型、沒有 `/rename`、沒有 `/stop`、沒有互動式 setup。
7. session 沒有凍結 system prompt 和工具清單（TS 版有，見 `store.ts` 的 prompts 表）。

## 開工前

```
swift build
swift test
swift format lint --recursive --strict Sources Tests
```

實機測試前先確認沒有另一個實例在跑同一個 bot token，否則 Telegram 回 409。
