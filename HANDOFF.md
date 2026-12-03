# 交接

給下一個接手的代理人／人類看的現況筆記。開發規範看 AGENT.md，專案說明看 README.md。

更新時間：2026-12-03，對應 commit `b76a5d8`（交接文件補上逐行比對 TS 版的結果）。

## 現在到哪了

Swift 版已經可以實際跑：Telegram 收訊息 → Anthropic 風格的模型 → 工具迴圈 → 回覆，
對話存在 SQLite，重啟接得回來。

已完成：

- 模組切好了：`Foundry` / `HTTPKit` / `SQLiteKit`（通用）、`AnthropicKit` / `TelegramKit`（SDK）、
  `JudgeKit`（Core / Adapters / Runtime / Tools）、`JudgeCLI`。
- 設定：`.judge/agents/<名稱>/` 的 `config.json` + `.env` + `IDENTITY.md` + `judge.db`，`maxSteps` 可調。
- 對話迴圈 `Agent`：每個聊天室一段進行中的對話、同一聊天室排隊處理、「正在輸入中」、步數上限、
  推論期間回報進度（`TurnStatus`）。
- 對話紀錄 `SessionStore`：一個聊天室多段對話，訊息即時寫入，讀回來會修復成 API 接受的形狀。
- 指令：`/new`、`/resume`（按鈕或編號）、`/rename`、`/status`，啟動時註冊成 Telegram 的指令選單。
- 工具：讀檔、寫檔、改檔、跑指令、ask（Telegram inline 按鈕，只有還在等回答的那則有效）。
- log 以一輪推論為單位，含時間、步數、token 用量、工具名稱與摘要。
- 測試 306 個全綠，lint 乾淨。

## 下一步：中止正在跑的那一輪（`/stop`）

2026-12-03 討論後決定這個先做。路線圖第 3 階段原本就有 `/stop`，這裡補上實際看過程式碼後
才發現的細節。

### 為什麼是它

現在長任務一旦開始就停不下來。用戶打「停，不要做了」會**排進佇列**，等那 30 步全部跑完
才輪到它——等於在事情做完之後才被聽到。這是每天都會遇到的痛，而不是未來的風險。

### 好消息：取消的管線早就接好了

這件事不用從頭做，材料都在：

- `Core/Model.swift`：`ModelClient` 的文件就寫著「取消時要盡快放棄」。
- `Core/Tool.swift`：`Tool` 的文件寫著「被取消時要盡快停下來」。
- `HTTPKit/JSONClient.swift`：`sendRaw` 已經會辨識 `CancellationError` 並往上丟，不當成可重試的失敗。
- `Tools/RunCommandTool.swift`：已經用 `withTaskCancellationHandler` 在取消時呼叫 `process.stop`。
- `Runtime/Agent.swift`：`repairHistory` 已經會把半截的工具呼叫補成「（執行中斷，沒有結果）」。

**缺的只有「按下開關」這一段。**

### 兩個會踩到的坑

**坑 1：`queues[chatID]` 存的是最新排進來的，不是正在跑的那個。**

```
訊息 A 正在跑  ← 要取消的是這個
訊息 B 排隊中  ← queues[chatID] 指向這個
```

直接 `queues[chatID]?.task.cancel()` 只會取消那個還在 `await previous?.value` 的等待者，
正在跑的 A 不受影響。要另外記一個「目前正在執行的是誰」。

**坑 2：指令本身也會排隊。**

`handleMessage` 把所有訊息（含 `/` 開頭的）都排進佇列，`runCommand` 是在 `process` 裡面才分流的。
所以 `/stop` 打下去也會排隊，等於沒用。中止必須在**進佇列之前**就攔下來。

（同一個問題也影響 `/status`：長推論期間問狀態要等推論結束才回。）

### 觸發方式：建議用按鈕，不要靠打字

狀態訊息本來就會原地更新，而 `ChoiceButton` 也是現成的。在狀態訊息上掛一顆「停止」，
跟撞步數上限時掛「繼續」是同一套做法：

```
🔧 第 7 步・正在執行 run_command
   swift build
   已經 42 秒
   [ 停止 ]
```

比猜關鍵字可靠（不用判斷「停」「不要了」「算了」哪些算），而且按鈕只在推論中存在，語意清楚。

### 還要處理的

- `TurnStatus.Outcome` 現在只有 `done` / `limited` / `failed`。取消會走進 `process` 的
  `catch`，被當成錯誤回報成「出錯了：…」。要加一個 `cancelled`，講法對齊步數上限那套。
- 中止後要在上下文留一則備註，否則模型下一輪會若無其事接著做（TS 版的 `STOPPED_NOTE`）。
- **前置條件**：子程序殺不乾淨（見「零碎但真實的缺口」第 7 項）。不解決的話，
  「中止」只是看起來中止了，孫程序還在跑。

## 最後一步做了什麼

### 這一輪：逐行比對 TS 版（最新，只改文件）

之前的路線圖是看文件和印象整理的，這次把 TS 版的 `agent.ts`、`tools.ts`、`store.ts`、
`profile.ts`、`context.ts`、`memory.ts`、`main.ts`、`prompt.ts`、`models.ts`、`setup.ts`、
`channels/telegram.ts`、`providers/anthropic-messages.ts` 整份讀完，跟 Swift 這邊對照。

結論：原本的路線圖沒有錯，但漏了八項，其中幾項很小、現在就會咬人。
全部補進下面的路線圖了（第 1 階段多了三項，另外開了「零碎但真實的缺口」一節）。
比對出來的差異清單見「跟 TS 版的差異」。

### 以步驟為單位的進度回報

主題是「人在手機上看得出代理人在幹嘛」。改了七次才定案，中間走過一段冤枉路
（見下面「繞過的路」），最後收斂成以步驟為單位。

**狀態訊息長這樣**

```
⏳ 開始 · 步驟 1                ← 送出第一次請求時才出現（0 秒不寫時間）
⏳ 步驟 3 · 經過 125 秒          ← 每步送出請求時更新
✅ 完成 · 21 步 · 經過 201 秒     ← 收工後留著
```

收尾有三種（`TurnStatus.Outcome`）：`✅ 完成`、`🚧 已達步數上限`、
`⚠️ 出錯了`（多一行原因）。後面都接「幾步 · 經過幾秒」。
撞到步數上限那則訊息附一顆「繼續」按鈕，按下去等同自己打「繼續」。
沒有新動作時每分鐘更新一次經過時間，證明還活著（`Agent.statusTick`）。

版面刻意只留數據：emoji 已經說明狀態，所以不寫「處理中」這類廢話；
段落之間用間隔點而不是破折號，手機上比較不擠。

時間一律顯示秒數，不換算成分鐘：Telegram 不接受把訊息改寫成完全一樣的內容（400
「message is not modified」）。顯示分鐘的話，單步卡超過一分鐘時定時更新送出的文字
會跟上一次一模一樣，log 每分鐘冒一行錯誤。秒數一直在增加就不會撞到。

三個決定：

- **送出第一次請求時就出現**，不再等 15 秒。試過更早（一收到訊息就送一則「推論開始」），
  但那之後只隔幾次資料庫寫入就被「步驟 1」蓋掉，等於沒顯示過，拿掉了。
- **每步送出請求時更新**，不是收到回應時。實測工具大多一秒內就跑完，
  真正久的是等模型回應，所以那段期間才需要看得見進度。
- **不報工具細節**。以步驟為單位就夠，工具名稱和參數在終端機 log 裡看得到。

**撞到步數上限時的行為**

跑滿 `maxSteps`（config.json 可調，預設 30）就停下，送一則說明加一顆「繼續」按鈕，
狀態訊息收在 `🚧 已達步數上限`。幾個刻意的選擇，都討論過：

- **按「繼續」是全新的一輪**，步數從 1 重新計數、時間從 0 重新算、TG 送新的一則狀態訊息。
  討論過讓步數接續（`→ 步驟 4`），但那需要 `Agent` 記住「上一輪撞過上限」，
  還要決定什麼時候清掉；而按鈕的本質只是「幫你打『繼續』兩個字」，
  程式這一層本來就沒有跨訊息的概念。維持簡單。
- **按鈕沒有特殊待遇**。callback_data 就是「繼續」，進到 `Agent` 跟你親手打完全一樣。
  所以打「繼續吧」「接著做」或任何別的話，走的都是同一條路，不會有不一致的狀態。
  「接得上」這件事發生在模型的理解層面（它看得到整段對話紀錄），不在程式的計數層面。
- **每批都是完整的 `maxSteps`**，可以一直按下去。上限不是總量管制，
  而是「每隔 N 步停下來問你一次」的檢查點，用來擋住失控的工具迴圈。
- **模型不知道有上限這回事**，所以可能被切在半路。但切點保證在工具結果寫回對話紀錄之後，
  不會留下半截的工具呼叫。想更保險的話可以往紀錄塞一則「因步數上限中斷」的備註
  （TS 版的 `STOPPED_NOTE`，見路線圖第 3 階段），目前沒做。

**每步的 log 多一欄「新」**（`Usage.summary`）

```
← 步驟  1  回應    3.5s  輸入  66555  快取  66336  輸出   131  新    350
```

「新」＝輸入扣掉快取命中再加輸出，跟結束行的「新」同一個定義，所以每步加總就是整輪的量。
以前要自己心算。

**問題有了結果就把按鈕收掉**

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

**繞過的路**

這一輪改了七次才定案，過程本身是有用的資訊：

1. 工具回報從「跑完才更新」改成「開始前就更新」（`8d3deb6`）——方向對，但還不夠。
2. 加了工具細節：`Tool.briefSummary(input:)`，檔案工具只顯示檔名，
   `run_command` 用字串切割抽出「指令 + 子命令 + 檔案」
   （`swift test 2>&1 | tail -3` → `swift test …`，`6ca2c05`）。
3. 又加了「等模型回應」當活動名稱（`7a03375`）。
4. 看實際 log 才發現：工具大多一秒內跑完，20 幾步裡沒有一個工具超過 1 秒，
   而每步等模型 2～22 秒。前面兩步做的工具細節幾乎看不到，還把版面的重點帶偏。
   於是整段拿掉，收斂成現在以步驟為單位的樣子（`4240088`）。

教訓：這種「給人看的東西」靠想的決定不了，要先跑起來看真實的 log。
如果之後想做「哪個工具跑很久」的提示，`git log` 找得回 `briefSummary` 那段實作。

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
當時的做法是推論超過 15 秒才送出一則狀態訊息，之後原地改寫：

```
⏳ 處理中 — 3 分鐘
第 7 步・run_command
```

每滿一分鐘更新經過時間，有新動作時立刻更新。結束時改成完成或出錯的樣子留著，
不會留下停在半路的「處理中」。
（延遲送出、進度的格式後來都改過，現在的樣子見最上面那節。）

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
- Telegram 的 `editMessageText` 不接受「改寫成跟目前完全一樣的內容」，會回 400
  `message is not modified`。任何定期改寫同一則訊息的功能都要確保內容每次都不同
  （狀態訊息因此顯示秒數而不是分鐘）。
- `ChoiceButton` 分成 label（顯示）和 payload（按下去送出的文字）。
  callback_data 上限 64 bytes，所以 ask 的選項最多中文約 21 字；
  清單類按鈕顯示完整標題、送出的是 `/resume 2`。

## 跟 TS 版的差異

2026-12-02 逐行讀完 TS 版全部原始碼後整理的。**不是**所有差異都要補上——
有些是 Swift 版刻意簡化的，標註在各項裡。沒列出來的部分，兩版行為相同。

### 刻意不一樣的（不用補）

- **judge 資料夾的解析**：TS 版找三層（執行目錄的 `judge.config.json` → `~/.judge/config.json`
  → 預設 `~/.judge`），Swift 版只認執行位置的 `.judge`，找不到就報錯。簡單且夠用。
- **ask 的 `endsTurn`**：Swift 版問完就結束這一輪，把球交還給用戶；TS 版是工具同步等用戶按，
  等待期間整輪卡著。Swift 的做法讓「用戶改用打字回答」自然變成下一輪的輸入，比較乾淨。
- **按鈕的 callback_data**：TS 版帶索引、選項文字留在記憶體；Swift 版直接把 payload 當
  callback_data，所以重啟後舊按鈕照樣能用、程式不用存狀態。代價見下面第 6 項。

### 零碎但真實的缺口（HANDOFF 之前沒記到）

1. **取名請求白付快取寫入費**。TS 版在「沒帶工具的一次性請求」時不標 `cache_control`；
   Swift 的 `AnthropicModel` 一律標。`/rename` 送的是整段逐字稿，等於每次付一次快取寫入
   卻永遠不會再讀到。修法：`AnthropicModel.complete` 在 `request.tools.isEmpty` 時
   把 `promptCache` 當成關閉。一行判斷。
2. **沒有 `/start` 和 `/help`**。Telegram 新對話的第一顆按鈕就是 `/start`，
   目前會回「不認識的指令」，第一印象很差。TS 版兩個都回指令說明（`helpText()`）。
   `Agent.commands` 已經是單一事實來源，說明可以直接從它生出來。
3. **指令解析比 TS 版弱**。Swift 只用空白切、大小寫敏感；TS 用 regex
   `^\/([A-Za-z0-9_]+)(?:@\S+)?(?:\s+([\s\S]*))?$`，會去掉群組裡的 `@botname`、轉小寫。
   影響小（私訊不會帶 @），但 `/New` 現在會失敗。
4. **IDENTITY.md 不存在時沒有預設身分**。TS 版的 `ensureIdentity` 會寫入一份
   `## 身份 / ## 人格 / ## 規則` 的骨架，之後在對話裡請它自己改；
   Swift 版讀不到就整段略過，代理人等於沒有身分。
5. **模型回空內容的處理不同**。TS 版把說明當成 assistant 訊息**寫進對話紀錄**，
   理由是保持 user / assistant 交替，否則下一則用戶訊息會被併進同一個 user turn，
   對同一個（可能被婉拒的）請求一直重試；而且會特別辨識 `stop_reason: refusal`。
   Swift 版只送訊息給用戶、不寫進紀錄。要改的話連同 refusal 的訊息一起處理。
6. **ask 的選項被 callback_data 綁死**。Swift 把選項文字直接當 callback_data，
   上限 64 bytes（中文約 21 字）、最多 6 個；TS 版傳索引，所以選項可以 60 字、最多 20 個。
   這是目前日常最常撞到的限制。要放寬就得在 `TelegramChannel` 記住「按鈕編號 → 選項文字」，
   等於放棄「重啟後舊按鈕還能用」那個好處，取捨要先問用戶。
7. **`run_command` 殺不乾淨**。TS 版用 `detached: true` + `kill(-pid)` 終止整個程序群組；
   Swift 的 Foundation `Process` 不給設程序群組，只能對 bash 本身送訊號，孫程序會變孤兒
   （`ShellProcess` 的註解有寫，但沒記進路線圖）。做 `/stop` 之前要先解決，
   否則「中止」只是看起來中止了。可能要用 `posix_spawn` 加 `POSIX_SPAWN_SETPGROUP`。
8. **`ModelClient` 沒有 `listModels`**。做 `/model` 要先加這個方法（可選），
   `AnthropicKit` 也要補 `GET /v1/models`（含分頁）。路線圖第 6 階段已經提到，
   這裡記下它是個協定層的改動，不只是 UI。
9. **撞到 `max_tokens` 是無聲的**。`AnthropicClient` 的 `maxTokens` 預設 16,000，
   而工具參數也算輸出——模型用 `write_file` 整份重寫一個檔案時，整份內容都是它生成的。
   `HANDOFF.md` 本身 13,095 字元，中文大約 1～1.5 token／字，等於 13,000～18,000 token，
   **已經在上限邊緣**。而 AGENT.md 又要求「做完一段落順手更新 HANDOFF」，所以這是會真的撞到的場景。
   撞到時 API 回 `stop_reason: "max_tokens"`，`StopReason.maxTokens` 也接得到，
   但 `Agent.runTurn` 從來不看它：回應被攔腰剪斷照樣送出去，可能寫出半截的檔案，用戶沒有任何提示。
   對照步數上限講得清清楚楚還附按鈕，這裡是同類問題的兩套標準。
   修法分三段，可以分開做：(a) 偵測 `stopReason == .maxTokens` 並告知用戶，幾行；
   (b) 把 `maxTokens` 調高（它是上限不是目標，調高不會變貴）；
   (c) 真的要開到 64K 以上才需要改成串流請求（`stream: true`），那是跨四層的改動。
   只有 (a) 是現在就該做的。

## 路線圖

這份清單是拿 Swift 版跟 TS 版（`~/workspace/Judge`）逐項對照出來的。
階段由上往下做，同階段內的項目可以分開 commit。劃掉的是已完成的，留著當對照。
**動手前先問用戶**（AGENT.md 的硬規則）。

### 第 1 階段：小而立即有感

| 項目 | 說明 | TS 版參考 |
| --- | --- | --- |
| system prompt 補段落 | 目前只有「身分」和「回覆」兩段，少了「## 工具」（講工作目錄在哪、指令沒有 stdin、要用 ask 給按鈕）和「## 關於 IDENTITY.md」（講用戶要改人格時該改哪個檔）。代理人現在不知道自己的工作目錄和 IDENTITY.md 路徑。 | `src/prompt.ts` |
| `/start`、`/help` | Telegram 新對話的第一顆按鈕就是 `/start`，現在會回「不認識的指令」。說明從 `Agent.commands` 生出來，不要再維護第二份。 | `src/agent.ts` 的 `helpText` |
| 預設身分 | IDENTITY.md 不存在或空的時候寫入骨架（`## 身份 / ## 人格 / ## 規則`），之後在對話裡請它自己改。現在是整段沒有身分。 | `src/profile.ts` 的 `ensureIdentity` |
| 取名請求不標快取 | `request.tools` 是空的時候不要標 `cache_control`：那是一次性請求，標了只白付寫入費。一行判斷。 | `src/providers/anthropic-messages.ts` |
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
`/stop` 已經提到最前面的「下一步」那一節，細節看那裡。

| 項目 | 說明 | TS 版參考 |
| --- | --- | --- |
| `/stop` | 中止目前這輪（推論 + 正在跑的指令），丟掉排隊中的訊息。不排隊，要馬上處理，否則得等這輪做完。中止後在上下文留一則系統備註，否則模型下一輪會接著做。 | `src/agent.ts` 的 `stop`、`STOPPED_NOTE` |
| 子程序殺得乾淨 | `/stop` 的前置。Foundation 的 `Process` 不給設程序群組，現在只對 bash 送訊號，孫程序會變孤兒。可能要改用 `posix_spawn` + `POSIX_SPAWN_SETPGROUP` 再 `kill(-pid)`。 | `src/tools.ts` 的 `signalGroup` |
| 新訊息中止重推 | 模型還在想時收到新訊息就中止它，合併後重新推論，只回一次。現在得排隊等完。 | `src/agent.ts` 的 `think` |
| 訊息批次合併 | 連打三則訊息應該一起回，不是回三次。工具執行期間傳來的訊息也要在下一次推論前併進去，不用等整輪做完。 | `src/agent.ts` 的 `waiting`、`takeWaiting` |
| 空回應寫進紀錄 | 模型回空內容時，TS 版把說明當 assistant 訊息寫進紀錄，維持 user / assistant 交替，否則下一則訊息會併進同一個 user turn，對同一個被婉拒的請求一直重試。順便辨識 `stop_reason: refusal`。 | `src/agent.ts` 的 `emptyResponseNote` |
| 指令解析對齊 | 用 regex 解析：去掉群組裡的 `@botname`、名稱轉小寫。現在 `/New` 會失敗。 | `src/agent.ts` 的 `parseCommand` |
| ~~heartbeat~~ | 已完成，而且比 TS 版多了步數（`TurnStatus`）。 | — |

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
| 凍結 system prompt | 一段對話固定用同一份 prompt，存進 DB。現在每次推論都重讀 IDENTITY.md，改一次就打斷 prompt cache，整段上下文要重新寫入。有了記憶之後更嚴重（記一條就失效一次）。DB 要加 TS 版那張依內容去重的 `prompts` 表，`sessions` 指過去。 | `src/agent.ts` 的 `frozenPrompt`、`src/store.ts` |
| 凍結工具清單 | 同理。合併策略：還在的照原順序、用目前的定義，移除的拿掉，新增的接最後。 | `src/agent.ts` 的 `mergeTools` |
| `/reload_prompt` | 凍結之後需要一個手動更新的出口。 | `src/agent.ts` 的 `reloadPrompt` |
| 快取 TTL auto 分層 | session 從 5m 開始，遇到第一次超過 5 分鐘的暫停就升級成 1h。只對「已經證明會被中斷」的對話付溢價。官方數據約降 40% 快取寫入費用，實作只是請求組裝時多一個判斷。 | `docs/prompt-cache-ttl.md` 第 5 節 |

`docs/prompt-cache-ttl.md` 還有 keep-alive 的研究，結論是複雜度高、要很多保護措施，
先不做。

### 第 6 階段：模型與設定管理

| 項目 | 說明 | TS 版參考 |
| --- | --- | --- |
| `/model` | 列出可用模型、分頁選單、換模型並寫回 config.json。需要 `ModelClient` 加可選的 `listModels`（協定層的改動），`AnthropicKit` 補 `GET /v1/models`（含分頁），再加一個依廠商前綴分組的純邏輯型別。 | `src/agent.ts` 的 `showModelMenu`、`src/models.ts` |
| ~~`/rename`~~ | 已完成（`SessionTitle` + `Agent.rename`）。 | — |
| 自動命名 | 目前標題固定是第一則訊息的前 40 字，`/resume` 清單會是一排長得差不多的句子。可以在對話有內容後請模型取個短名（`SessionTitle.request(for:)` 已經可以直接用）。代價是每段對話多一次模型呼叫。用戶傾向「自動取一次，不滿意再用 `/rename` 改」。 | `src/agent.ts` 的 `suggestTitle` |
| 互動式 setup | `judge setup <名稱>` 問答式建立代理人資料夾。現在只能手寫 config.json 和 .env。 | `src/setup.ts` |

### 沒有排進去的

- **ask 的選項放寬**：現在選項文字直接當 callback_data，所以最多 6 個、每個 64 bytes
  （中文約 21 字）。要放寬就得在 `TelegramChannel` 記住「按鈕編號 → 選項文字」，
  等於放棄「重啟後舊按鈕還能用、程式不用存狀態」那個好處。是取捨不是缺陷，動手前先問用戶。
- **串流回應**：首字要等整個回應產生完。要改 `ModelClient` 協定和 SDK，影響面大，
  目前沒有強烈需求。
- **寫檔、跑指令的核准**：目前全部直接執行。等第 4 階段的 `requestApproval` 做好之後
  才有基礎，但要不要開預設值得再討論（會很吵）。
- **上下文壓縮／摘要**：等第 2 階段做完、確定光靠警告不夠再說。
- **多層 judge 資料夾解析**：見「跟 TS 版的差異」，刻意簡化，不打算補。

## 開工前

```
swift build
swift test
swift format lint --recursive --strict Sources Tests
```

實機測試前先確認沒有另一個實例在跑同一個 bot token，否則 Telegram 回 409。
