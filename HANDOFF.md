# 交接

給下一個接手的代理人／人類看的現況筆記。開發規範看 AGENT.md，專案說明看 README.md。

更新時間：2026-12-02，對應「這一輪：看得懂的進度回報」做完之後。

## 現在到哪了

Swift 版已經可以實際跑：Telegram 收訊息 → Anthropic 風格的模型 → 工具迴圈 → 回覆，
對話存在 SQLite，重啟接得回來。

已完成：

- 模組切好了：`Foundry` / `HTTPKit` / `SQLiteKit`（通用）、`AnthropicKit` / `TelegramKit`（SDK）、
  `JudgeKit`（Core / Adapters / Runtime / Tools）、`JudgeCLI`。
- 設定：`.judge/agents/<名稱>/` 的 `config.json` + `.env` + `IDENTITY.md` + `judge.db`，`maxSteps` 可調。
- 對話迴圈 `Agent`：每個聊天室一段進行中的對話、同一聊天室排隊處理、「正在輸入中」、步數上限、
  推論超過 15 秒回報進度（`TurnStatus`）。
- 對話紀錄 `SessionStore`：一個聊天室多段對話，訊息即時寫入，讀回來會修復成 API 接受的形狀。
- 指令：`/new`、`/resume`（按鈕或編號）、`/rename`、`/status`，啟動時註冊成 Telegram 的指令選單。
- 工具：讀檔、寫檔、改檔、跑指令、ask（Telegram inline 按鈕，只有還在等回答的那則有效）。
- log 以一輪推論為單位，含時間、步數、token 用量、工具名稱與摘要。
- 測試 318 個全綠，lint 乾淨。

## 最後一步做了什麼

### 這一輪：看得懂的進度回報（最新）

主題是「人在手機上看得出代理人在幹嘛」。五個小改動，都在
`TurnStatus` / `TelegramChannel` / 工具的 summary 這幾個地方。

**1. 每步的 log 多一欄「新」**（`Usage.summary`）

```
← 步驟  1  回應    3.5s  輸入  66555  快取  66336  輸出   131  新    350
```

「新」＝輸入扣掉快取命中再加輸出，跟結束行的「新」同一個定義，所以每步加總就是整輪的量。
以前要自己心算。

**2. 狀態訊息改在工具開始前更新**

原本是工具跑完才更新，所以跑兩分鐘的測試期間，手機上顯示的是上一個已經結束的工具。
改成跑之前就回報，TG 的時機跟終端機 log 一致。

**3. 狀態訊息多一行細節**

```
⏳ 處理中 — 3 分鐘
第 7 步・run_command
swift test …
```

`Tool` 加了 `briefSummary(input:)`，預設等於 `summary(input:)`（終端機 log 用的那份）：

- 檔案工具：路徑只留檔名（`Sources/…/Agent.swift` → `Agent.swift`）
- `run_command`：抽出骨架——指令、子命令、最後一個像路徑的裸詞；
  管線和重導向這些「怎麼做」的雜訊丟掉。`swift test 2>&1 | tail -3` → `swift test …`
  （結尾的「…」表示後面還有別段）

抽骨架是啟發式的（字串切割，不用 regex）：猜錯頂多顯示得少一點，不會破版，
所以不值得為了精準去解析 bash 語法。用字數截斷當保險（`briefWidth` 60 字），
正常的指令根本碰不到。終端機 log 維持完整的第一行不變——那裡欄寬固定、資訊多比較好。

`isBareWord` / `looksLikePath` / `lastPathSegment` 是為此加進 `Foundry` 的字串判斷。

**4. 送出請求時也回報**

每一步送出請求給模型時顯示「第 46 步・等模型回應」。一般只等幾秒看不太到，
但模型卡住時這是唯一看得出在等什麼的線索。收到回應不另外回報——
接下來不是跑工具（有自己的回報）就是講完話收工，都很即時。

`TurnStatus.Progress` 的 `tool` 因此改名成 `activity`：那一欄裝的是「正在做什麼」，
可能是工具名稱也可能是「等模型回應」。

**5. 問題有了結果就把按鈕收掉**

用戶不按按鈕、直接打字回答時，`TelegramChannel` 會把等待中的那則問題收掉。
按鈕留在上面很容易誤按，而那句答案會接到完全不同的上下文去。

問題有結果時一律「整則改寫成結果」並移除按鈕，三條路一致：
按了是「✅ 選項」、打字是「✍️ 已直接回覆」、按到舊的是「⏹ 這個問題已經過去了」。
不保留原本的問句，因為 ask 的問句很短（「你要哪種？」），脈絡都在前一則 preamble；
保留的話 bot 還得自己記住送出去的文字（Telegram 沒有依 ID 讀回訊息的方法，
`editMessageText` 又是整則覆寫）。

`LatestPrompt` 因此只存訊息 ID，判斷改成 `claim`：認領到就移除，
按過或打字過的問題不會再被認領第二次。清掉只發生在收到**用戶的**訊息時，
代理人自己送出的訊息（例如 ask 的 preamble）不影響等待中的問題。

### `/rename`

幫目前這段對話改名。`/rename 名稱` 直接寫進資料庫；`/rename` 不帶參數就請模型取。

取名那次是獨立於對話之外的一次性請求：把 history 壓成純文字逐字稿當素材，
用專屬的 system prompt 另外發一次，問答都不寫進對話紀錄。理由有兩個——
Messages API 規定紀錄裡有工具呼叫就一定要附工具定義，而取名這次不該讓模型動工具；
而且寫進去的話之後每一輪推論都要重送這段問答。代價是這次請求吃不到 prompt cache。

組請求和清理回覆的邏輯都在 `SessionTitle`，`Agent` 只負責流程，純邏輯好測。

在那之前做了四件事（`49f7bc7`、`52acdc0`、`eb76712`、`478946d`），都跟「用戶看得到什麼」有關。
更早的歷史看 `git log`，這裡只留還需要知道理由的部分。

### 推論期間回報進度（`478946d`）

一輪跑十幾步時用戶只看得到「正在輸入中」，實測等過 4 分鐘像當機。
現在推論超過 15 秒就送出一則狀態訊息，之後原地改寫：

```
⏳ 處理中 — 3 分鐘
第 7 步・run_command
```

每滿一分鐘更新經過時間，有新動作時立刻更新。結束時改成「✅ 完成 — 3 分鐘」
或「⚠️ 出錯了 — …」留著，不會留下停在半路的「處理中」。
15 秒內結束的對話完全不送，維持安靜。（更新的時機和內容後來改過，見最上面那節。）

`Channel` 新增 `sendStatus` 回傳 `StatusMessage`（一個 `update` 閉包），
不支援改寫的通訊軟體用預設實作回傳 `.unsupported`，呼叫端不必分兩套寫法。
Telegram 這側靜音送出，長任務更新好幾次才不會一直讓手機響。

### 只有最新一則問題的按鈕能按（`eb76712`）

按鈕的 payload 會變成一則普通訊息接在對話的最後面，所以按下舊問題的按鈕時，
那句回答會脫離原本的上下文——中間可能隔了幾十則訊息，甚至已經 `/new` 換了一段對話，
代理人只會看到突然冒出來的一句話。

`TelegramChannel` 記住每個聊天室最新一則帶按鈕的訊息編號（`LatestPrompt` actor）。
按鈕事件進來時比對，不是那一則就把原訊息改寫成「⏹ 這個問題已經過去了」，
不產生任何訊息。重啟後記憶清空，舊按鈕一律失效——重啟後代理人對當時的狀況也沒有記憶了。

判斷放在 `TelegramChannel` 而不是 `Agent`：按鈕的有效期是通訊軟體的細節，
`Agent` 不該認識按鈕。

### 啟動時註冊指令選單（`52acdc0`）

Telegram 的指令選單存在伺服器端、綁在 bot token 上。TS 版註冊過六個指令，
換成 Swift 版後沒有覆蓋，所以選單一直列著 `/rename`、`/model`、`/stop` 這些
Swift 版根本不認得的指令，按下去只會回「不認識的指令」。

`setMyCommands` 是整份覆蓋，不需要先刪。`Agent.commands` 是指令的單一事實來源，
有一個測試會逐一執行清單上的每個指令，確認不會落到「不認識的指令」分支，
避免之後加指令時忘了同步。

### ask 的說明和問題分成兩則（`49f7bc7` 之後）

原本只有「這一步沒有工具呼叫」時才把模型的文字送給用戶，但模型習慣
把分析寫在文字裡、只把問句放進工具參數，所以 ask 之前的說明整段被當成
中間過程丟掉，用戶只收到一句沒頭沒尾的問題加按鈕。現在把那段文字當
`preamble` 透過 `ToolContext` 傳進工具，問用戶時先送一則說明、再送問題加按鈕。

分兩則的理由：說明可能很長，而單則訊息有長度上限，併在一起會連問題都送不出去；
兩則的分層也剛好是「我想了什麼」和「我要問你什麼」。說明送失敗只記 log，不擋住問題。
帶按鈕的一定是最後送出的那則，`LatestPrompt` 的判斷才不會失準。

按下選項後，原訊息整則改寫成「✅ 按下去的選項」並移除按鈕（詳見最上面那節）。

按鈕移除後留下的是純文字，所以用 ✅ 讓那一行看得出是「已經選了的答案」。
討論過保留選中的那顆按鈕（視覺較連續），
但 Telegram 沒有停用狀態的按鈕，留著只會讓人以為還能互動。

已知待辦：桌面版 Telegram 會把按鈕列壓縮成訊息文字的寬度，問句很短而選項很長時
按鈕會被從中間省略。拆開後更容易碰到，等實際遇到再處理。

## 需要留意的點

- 對話完全不裁切，「100 則就丟最舊」已經拿掉（見路線圖第 2 階段）。
- 一輪出錯時不丟棄整輪，改用 `repairHistory` 把半截的工具呼叫補成「中斷」。
- 連續的用戶訊息在記憶體裡合併成一則，資料庫分開存，讀回來時再合併
  （`SessionStore.repaired(_:)`）。Anthropic 要求 user / assistant 嚴格交替，
  而工具結果也算 user，所以緊接在後的真實用戶訊息只能併進去。
- `SQLiteKit` 用系統內建的 libsqlite3，不裝套件。連線指標放在獨立的 `Connection` class，
  因為 actor 的 deinit 不能碰隔離狀態；`transaction` 收敘述陣列而不是閉包，
  避免呼叫端的程式跨進 actor 讓交易涵蓋到別人的敘述。
- `ChoiceButton` 分成 label（顯示）和 payload（按下去送出的文字）。
  callback_data 上限 64 bytes，所以 ask 的選項最多中文約 21 字；
  清單類按鈕顯示完整標題、送出的是 `/resume 2`。

## 路線圖

這份清單是拿 Swift 版跟 TS 版（`~/workspace/Judge`）逐項對照出來的。
階段由上往下做，同階段內的項目可以分開 commit。劃掉的是已完成的，留著當對照。
**動手前先問用戶**（AGENT.md 的硬規則）。

### 第 1 階段：小而立即有感

| 項目 | 說明 | TS 版參考 |
| --- | --- | --- |
| system prompt 補段落 | 目前只有「身分」和「回覆」兩段，少了「## 工具」（講工作目錄在哪、指令沒有 stdin、要用 ask 給按鈕）和「## 關於 IDENTITY.md」（講用戶要改人格時該改哪個檔）。代理人現在不知道自己的工作目錄和 IDENTITY.md 路徑。 | `src/prompt.ts` |
| pid 鎖 | 同一個代理人跑兩個會搶同一個 bot token，Telegram 回 409，而且兩個程式寫同一份 DB。`AgentPaths` 要加 `pid` 路徑，啟動時寫入、結束時清掉；留下來的 pid 檔對應的程式已經不在就直接接手。 | `src/profile.ts` 的 `acquireLock` |
| ~~指令選單註冊~~ | 已完成（`Agent.commands` + `Channel.setCommands`）。 | — |

### 第 2 階段：上下文安全

現在完全沒有 token 控制：不計量、不警告，爆了只會收到一行原始錯誤，而且只能 `/new`。
長對話必定會撞到，優先度最高。

| 項目 | 說明 | TS 版參考 |
| --- | --- | --- |
| 上限推斷 | 設定檔的 `contextWindow` → 模型名稱對照表 → 預設 200k。 | `src/context.ts` 的 `resolveContextWindow` |
| 用量警告 | 超過 80% 提醒開新的一段，一段只提醒一次。`SessionInfo.lastInputTokens` 已經在存了，資料是現成的。 | `src/agent.ts` 的 `warnIfNearlyFull` |
| 爆掉時講清楚 | 辨識 context too long 的錯誤，從訊息反推實際上限，告訴用戶怎麼改設定，而不是丟原文。 | `src/context.ts` 的 `ContextTooLongError` |
| `/resume` 擋下裝不下的 | 切回太大的舊對話會每則訊息都失敗，不如直接拒絕。 | `src/agent.ts` 的 `resume` |

做完這階段才適合考慮壓縮或摘要，不要一開始就做。

### 第 3 階段：互動體感

進度回報已經做了，剩下的是「中途改變主意」這件事：現在一旦開始處理就停不下來，
也不能插話，只能等它跑完。

| 項目 | 說明 | TS 版參考 |
| --- | --- | --- |
| `/stop` | 中止目前這輪（推論 + 正在跑的指令），丟掉排隊中的訊息。不排隊，要馬上處理，否則得等這輪做完。中止後在上下文留一則系統備註，否則模型下一輪會接著做。 | `src/agent.ts` 的 `stop`、`STOPPED_NOTE` |
| 新訊息中止重推 | 模型還在想時收到新訊息就中止它，合併後重新推論，只回一次。現在得排隊等完。 | `src/agent.ts` 的 `think` |
| 訊息批次合併 | 連打三則訊息應該一起回，不是回三次。 | `src/agent.ts` 的 `waiting` |
| ~~heartbeat~~ | 已完成，而且比 TS 版多了步數、正在做什麼和處理的對象（`TurnStatus`）。 | — |

這階段需要 `Tool.run` 能被取消。Swift 的 Task cancellation 天生支援，
但 `RunCommandTool` 要確認子程序真的會被殺掉。

### 第 4 階段：記憶

跨對話的長期記憶，整塊還沒有。TS 版是 `MEMORY.md`（一行一條、帶分類標籤）
加一個 `memory` 工具（add / replace / remove），寫入可選要不要先請用戶核准。

| 項目 | 說明 | TS 版參考 |
| --- | --- | --- |
| 核准機制 | `ToolContext` 現在只有 `ask`，要加 `requestApproval`。寫檔、跑指令之後也會用到，所以先做這個。 | `src/agent.ts` 的 `requestApproval` |
| `MEMORY.md` 讀寫 | 解析、套用變動、字數上限、先寫暫存檔再改名。純邏輯，好測。`AgentPaths` 要加回 `memory` 路徑（`dir + "/MEMORY.md"`，曾經有、因為一直沒人用而刪掉）。 | `src/memory.ts` |
| memory 工具 | 工具的 description 很長，是刻意的：什麼該記、什麼不該記、怎麼寫，全靠它教模型。 | `src/memory.ts` 的 `createMemoryTool` |
| system prompt 接上 | 記憶內容放進 prompt 末尾。 | `src/prompt.ts` |

### 第 5 階段：凍結與快取

| 項目 | 說明 | TS 版參考 |
| --- | --- | --- |
| 凍結 system prompt | 一段對話固定用同一份 prompt，存進 DB。現在每次推論都重讀 IDENTITY.md，改一次就打斷 prompt cache，整段上下文要重新寫入。有了記憶之後更嚴重（記一條就失效一次）。 | `src/agent.ts` 的 `frozenPrompt` |
| 凍結工具清單 | 同理。合併策略：還在的照原順序、用目前的定義，移除的拿掉，新增的接最後。 | `src/agent.ts` 的 `mergeTools` |
| `/reload_prompt` | 凍結之後需要一個手動更新的出口。 | `src/agent.ts` 的 `reloadPrompt` |
| 快取 TTL auto 分層 | session 從 5m 開始，遇到第一次超過 5 分鐘的暫停就升級成 1h。只對「已經證明會被中斷」的對話付溢價。官方數據約降 40% 快取寫入費用，實作只是請求組裝時多一個判斷。 | `docs/prompt-cache-ttl.md` 第 5 節 |

`docs/prompt-cache-ttl.md` 還有 keep-alive 的研究，結論是複雜度高、要很多保護措施，
先不做。

### 第 6 階段：模型與設定管理

| 項目 | 說明 | TS 版參考 |
| --- | --- | --- |
| `/model` | 列出可用模型、分頁選單、換模型並寫回 config.json。需要 `ModelClient` 加可選的 `listModels`。 | `src/agent.ts` 的 `showModelMenu` |
| ~~`/rename`~~ | 已完成（`SessionTitle` + `Agent.rename`）。 | — |
| 自動命名 | 目前標題固定是第一則訊息的前 40 字，`/resume` 清單會是一排長得差不多的句子。可以在對話有內容後請模型取個短名（`SessionTitle.request(for:)` 已經可以直接用）。代價是每段對話多一次模型呼叫。用戶傾向「自動取一次，不滿意再用 `/rename` 改」。 | `src/agent.ts` 的 `suggestTitle` |
| 互動式 setup | `judge setup <名稱>` 問答式建立代理人資料夾。現在只能手寫 config.json 和 .env。 | `src/setup.ts` |

### 沒有排進去的

- **串流回應**：首字要等整個回應產生完。要改 `ModelClient` 協定和 SDK，影響面大，
  目前沒有強烈需求。
- **寫檔、跑指令的核准**：目前全部直接執行。等第 4 階段的 `requestApproval` 做好之後
  才有基礎，但要不要開預設值得再討論（會很吵）。
- **上下文壓縮／摘要**：等第 2 階段做完、確定光靠警告不夠再說。

## 開工前

```
swift build
swift test
swift format lint --recursive --strict Sources Tests
```

實機測試前先確認沒有另一個實例在跑同一個 bot token，否則 Telegram 回 409。
