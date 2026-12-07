# 交接

現況筆記。開發規範看 AGENT.md，專案說明看 README.md。
**改任何東西之前都要先用 ask 問過用戶**（AGENT.md 的硬規則）。

這份文件只寫「現在是什麼樣子」和「不看就會改錯的理由」。
某個功能當初為什麼那樣做，`git log` 的 commit 訊息裡有完整的來龍去脈。

更新時間：2026-12-07，對應加上延伸思考的那個 commit。

## 現在到哪了

Swift 版可以實際跑：Telegram 收訊息 → Anthropic 風格的模型 → 工具迴圈 → 回覆，
對話存 SQLite，重啟接得回來。測試 395 個全綠，lint 乾淨。

- **模組**：`Foundry` / `HTTPKit` / `SQLiteKit`（通用）、`AnthropicKit` / `TelegramKit`（SDK）、
  `JudgeKit`（Core / Adapters / Runtime / Tools / Commands）、`JudgeCLI`。
- **Agent 的分工**：`Agent` 只決定訊息要排隊、併批還是中止；一輪推論是 `TurnRunner`、
  指令是 `Commands/` 裡各自的 `ChatCommand`、對話狀態和存取是 `Conversations`、
  分批是 `Inbox`、每個聊天室依序處理是 `ChatQueue`。`TurnRunner` 透過 `TurnHost`
  協定跟 Agent 要插話和「可被新訊息中止的模型請求」，不認識佇列。
- **設定**：`.judge/agents/<名稱>/` 的 `config.json` + `.env` + `IDENTITY.md` + `judge.db`。
- **對話**：每個聊天室一段進行中的對話，同一聊天室排隊處理，步數上限（預設 30）到了停下來
  附「繼續」按鈕。訊息即時寫入資料庫，讀回來會修復成 API 接受的形狀。
- **指令**：`/new`、`/resume`、`/rename`、`/status`，啟動時註冊成 Telegram 的指令選單。
- **工具**：讀檔、寫檔、改檔、跑指令、ask（inline 按鈕）。
- **延伸思考**：預設關閉，provider 的 `settings.thinking` 填 token 預算就開。
  推理內容存進對話紀錄（`ContentBlock.reasoning`，帶 `provider` 標記），log 記前 80 字。
- **狀態訊息**：推論期間顯示步驟和經過秒數，掛一顆 [⏹ 停止]，收工時改成完成／上限／出錯。
- **停止與插話**：停止按鈕中止整輪（推論 + 執行中的指令 + 同一步剩下的工具 + 排隊的訊息）；
  打字一律是插話，會併進下一次請求的上下文。Ctrl+C / SIGTERM 會先殺乾淨再退出。
- **佔用鎖**：同一個代理人只能跑一個（`judge.pid`），不同代理人可以並存。
- **log**：一輪推論一段，含時間、步數、token 用量、工具名稱與摘要。

## 還沒做的

由上往下做，同一段裡的項目可以分開 commit。TS 版（`~/workspace/Judge`）有對應實作可以參考。

### 上下文安全（優先度最高）

現在完全沒有 token 控制：不計量、不警告，爆了只收到一行原始錯誤，而且只能 `/new`。
長對話必定會撞到。

- 上限推斷：設定檔的 `contextWindow` → 模型名稱對照表 → 預設 200k。
  Anthropic 的 `GET /v1/models/{id}` 有 `max_input_tokens`，但閘道不一定實作，退路要留。
- 用量警告：超過 80% 提醒開新的一段，一段只提醒一次（`SessionInfo.lastInputTokens` 是現成的）。
- 爆掉時講清楚：辨識 context too long，從訊息反推實際上限，告訴用戶怎麼改設定。
- `/resume` 擋下裝不下的舊對話。

做完這段才適合考慮壓縮或摘要。

### 推理內容（thinking / reasoning）

已經做好，預設關閉。provider 的 `settings.thinking` 填 token 預算就開啟
（見 README）。還沒做的只剩「開啟之後實際跑起來的調校」：

- 沒有實機驗證過。開了之後 `maxTokens` 的壓力會變大（推理也算輸出），
  撞到 `max_tokens` 本來就是無聲的（見下面「零碎的」）。
- 推理文字只寫進 log，不顯示在 Telegram。要改成顯示的話先想清楚版面。

### system prompt 與身分

- 補段落：目前只有「身分」和「回覆」，少了「## 工具」（工作目錄在哪、指令沒有 stdin）
  和「## 關於 IDENTITY.md」。代理人現在不知道自己的工作目錄和 IDENTITY.md 路徑。
- 預設身分：IDENTITY.md 不存在時寫入骨架，現在是整段沒有身分。

提示詞怎麼寫要跟用戶一起看。

### 記憶

跨對話的長期記憶，整塊還沒有。TS 版是 `MEMORY.md`（一行一條、帶分類標籤）加一個
`memory` 工具（add / replace / remove）。

- 核准機制：`ToolContext` 現在只有 `ask`，要加 `requestApproval`（寫檔、跑指令之後也會用到）。
- `MEMORY.md` 讀寫：解析、套用變動、字數上限、先寫暫存檔再改名。純邏輯，好測。
- memory 工具：description 要很長，什麼該記、什麼不該記全靠它教模型。
- 接進 system prompt 末尾。

### 凍結與快取

- 凍結 system prompt 和工具清單：現在每次推論都重讀 IDENTITY.md，改一次就打斷 prompt
  cache，整段上下文要重新寫入；有了記憶之後更嚴重。要加一張依內容去重的 `prompts` 表。
- `/reload_prompt`：凍結之後需要手動更新的出口。
- 快取 TTL 分層：從 5m 開始，遇到第一次超過 5 分鐘的暫停才升級成 1h。
  細節見 TS 版的 `~/workspace/Judge/docs/prompt-cache-ttl.md`（裡面的 keep-alive 結論是不做）。

### 模型與設定管理

- `/model`：列出可用模型、換模型並寫回 config.json。要先給 `ModelClient` 加可選的
  `listModels`（協定層改動），`AnthropicKit` 補 `GET /v1/models`（含分頁）。
- 自動命名：目前標題是第一則訊息的前 40 字，`/resume` 清單會是一排雷同的句子。
  `SessionTitle.request(for:)` 可以直接用。用戶傾向「自動取一次，不滿意再 `/rename`」。
- 互動式 setup：`judge setup <名稱>`，現在只能手寫 config.json 和 .env。

### 零碎的

- **撞到 `max_tokens` 是無聲的**：`maxTokens` 預設 16,000，而工具參數也算輸出，
  `write_file` 整份重寫大檔時很接近上限。API 回 `stop_reason: "max_tokens"`、
  `StopReason.maxTokens` 也接得到，但 `TurnRunner.runSteps` 從來不看：回應被攔腰剪斷照樣送出，
  可能寫出半截的檔案。先做偵測並告知用戶（幾行）就好；調高 `maxTokens` 不會變貴；
  要開到 64K 以上才需要改成串流，那是跨四層的改動。**用戶說先不要做。**
- **空回應沒寫進紀錄**：模型回空內容時只送訊息給用戶。TS 版會寫一則 assistant 訊息，
  維持 user / assistant 交替，否則下一則用戶訊息會併進同一個 user turn，
  對同一個（可能被婉拒的）請求一直重試。順便辨識 `stop_reason: refusal`。
- **ask 的選項被 callback_data 綁死**：最多 6 個、每個 64 bytes（中文約 21 字）。
  要放寬就得在 `TelegramChannel` 記住「按鈕編號 → 選項文字」，等於放棄「重啟後舊按鈕還能用」。
  是取捨不是缺陷，動手前先問。
- **Telegram 回 409 時完全不吭聲**：409 是「有人在搶同一個 token」的鐵證，
  pid 鎖抓不到跨目錄、跨機器的衝突，這是第二道防線。現在用戶只會覺得 bot 時好時壞。

### 明確不做的

- `/start`、`/help`：有白名單、只有用戶自己會用；指令選單已經註冊，打 `/` 就列得出說明。
- 串流回應：要改 `ModelClient` 協定和 SDK，影響面大，目前沒有強烈需求。
- 寫檔、跑指令的核准：等 `requestApproval` 做好才有基礎，而且會很吵，要再討論。
- 多層 judge 資料夾解析：只認執行位置的 `.judge`，找不到就報錯。刻意簡化。
- `@botname` 的剝除：私訊用不到。

## 不看就會改錯的

### Anthropic Messages API

- **user / assistant 必須嚴格交替**，而工具結果也算 user。所以緊接在工具結果之後的真實
  用戶訊息只能**併進那一則**，不能自己插在中間——插話之所以放在每一步開頭接走
  （`TurnRunner.takeWaiting`），就是因為那一刻上下文保證完整。
- 連續的用戶訊息在記憶體裡合併成一則，資料庫分開存，讀回來時再合併（`SessionStore.repaired`）。
- 一輪出錯時不丟棄整輪，用 `Conversations.repair` 把半截的工具呼叫補成「中斷」。
- **紀錄裡有工具呼叫就一定要附工具定義**。`/rename` 的取名請求因此不帶對話本身，
  它是獨立於對話之外的一次性請求，問答都不寫進紀錄。
- 快取斷點標在 system 和**最後兩則**用戶訊息：最後一則讓下次讀得到，倒數第二則確保這次
  命中上次寫入的（Anthropic 只往回找 20 個 block）。
- 一次性請求要設 `ModelRequest.cachePrompt = false`：寫進去的快取永遠不會被讀到，
  卻要付 1.25 倍寫入費。**判斷「是不是一次性」的是呼叫端，轉接器不要從 `tools.isEmpty` 去猜。**
- **推理（thinking）的有效期只有一輪工具迴圈**：assistant 回了 thinking + tool_use 之後，
  送工具結果回去的那一次請求必須把 thinking 連 `signature` 原樣帶上，否則 400。
  輪次結束就沒用了，API 會自己忽略。存進資料庫是為了「工具跑到一半當機、重啟後要續上」——
  那一刻讀回來的對話正好停在那個形狀，沒存就會每次 `/resume` 都 400。
- **關閉延伸思考時，歷史裡殘留的 thinking 一定要濾掉**，帶著送出去會被拒絕。
  換服務商同理：簽章只有原廠認得，所以 `Reasoning` 一定要帶 `provider` 標記
  （`AnthropicModel.block(_:keepReasoning:)` 兩種情況都擋）。

### Telegram

- **指令由 Telegram 標的 `bot_command` entity 認，不要自己看斜線。** 它的規則是
  斜線加 1 到 32 個 **ASCII 英數或底線**，所以之後加指令**不能取中文名**。
  中文開頭的訊息連 `entities` 欄位都不會有（不是空陣列）。
  entity 只涵蓋**指令名**，參數要自己從後面截，而 `offset` / `length` 的單位是
  **UTF-16 碼元**（參數有 emoji 時用字元數會切錯位）。
  它**不幫忙正規化**：`/New` 拿到的就是 `/New`，我們刻意維持大小寫敏感。
- 按鈕的 callback_data **沒有 entity**（那是替用戶輸入標的），所以 `/resume 2` 這類
  payload 是 `TelegramChannel` 自己認的。那是程式組的字串、格式已知，不算猜。
- `editMessageText` 不接受改寫成**完全一樣**的內容，會回 400 `message is not modified`。
  任何定期改寫同一則訊息的功能都要確保內容每次都不同（狀態訊息因此顯示秒數不顯示分鐘）。
  不帶 `reply_markup` 會把按鈕拿掉，所以狀態訊息每次改寫都要重新帶上。
- **`ChoiceButton` 和 `ControlAction` 是兩回事**：選項按下去等同打字、會進對話；
  控制按鈕是對代理人下的命令，不經過模型。callback_data 用 `#control:` 前綴分開。
- 同一個 bot token 只能有一個 `getUpdates`，實機測試前先確認沒有別的實例在跑。

### 刻意這樣設計的

- **沒有 `/stop` 指令**。打字一律是插話，由模型理解後決定要不要停；強制中斷是狀態訊息上的
  按鈕，不經過模型——模型已經在亂搞的時候，正是好好跟它講最不可靠的時候。
- **工具執行期間插話不殺工具**，等它跑完再併。光看訊息分不出是補充還是喊停，
  誤殺跑了五分鐘的 build 很虧。等不了就按停止。
- **等模型回應期間插話會中止重問**。不中止的話模型是在看不到那句話的情況下決定下一步，
  白跑一步而且會回兩次。重問大多命中快取。
- **步數上限不是總量管制**，是「每隔 N 步停下來問一次」的檢查點，用來擋失控的工具迴圈。
  按「繼續」是全新的一輪，步數重新計數——那顆按鈕的本質只是幫你打「繼續」兩個字。
- **只有最新一則帶按鈕的訊息能按**（`LatestPrompt`）。按舊問題的按鈕時，那句回答會脫離
  原本的上下文。重啟後一律失效，因為代理人對當時的狀況也沒有記憶了。

### 子程序與訊號

- 跑指令的子程序在**獨立的程序群組**裡（Foundation 的預設行為）。好處是可以單方面掐死
  失控的指令而不影響自己；代價是 Ctrl+C 這種「對前景群組喊話」的機制跨不過去，
  要自己轉發（`Runtime.installInterruptHandlers`）。
- 送訊號用 `kill(-pid, …)` 打整個群組，**負號不能漏**。但自己跟子程序同組時不能用群組寫法，
  會連自己一起殺。送訊號前比對啟動時間，防 pid 重用：寧可漏掉孤兒，也不要殺到陌生人。
- macOS 的 `killpg` 失敗時回 **EPERM 不是 ESRCH**（群組只剩殭屍時），錯誤處理要接。
- 已知漏法：指令自己 `setsid` 逃出群組、或 bash 先結束而子孫還活著。要補就是補
  「送訊號前快照整棵子孫樹、殺完再掃一遍」（Hermes 的做法）。
- 訊號處理那段要在 `exit` 之前 `release()` pid 鎖：`exit` 不會跑 defer。

### 其他

- `ContentBlock` 的 Codable 是**自己寫的**，不要改回編譯器合成。合成出來的是
  `{"text":{"_0":"…"}}`，`_0` 是 associated value 的位置代號，改個參數標籤就換名字，
  資料庫裡的舊紀錄立刻解不開。現在是 `{"type":"text",…}`，欄位名自己定，與 enum 寫法脫鉤。
  **沒有舊格式相容**：換格式那次用戶直接砍了 judge.db。
- `SessionStore.repaired` 做三件事，順序不能換：先丟孤兒工具結果（沒有對應呼叫的結果，
  以及清空後變成空殼的訊息）、再合併連續同角色、最後補缺少結果的工具呼叫。
  孤兒要先清，因為清完可能空掉一則訊息，角色才會需要重新合併。
- 訊息解不開時會記 log（`SessionStore` 收一個 `Logger`）。少一則訊息會讓後面的工具結果
  變孤兒、整段對話送不出去，不能默默發生。
- `SQLiteKit` 用系統內建的 libsqlite3。連線指標放在獨立的 `Connection` class，
  因為 actor 的 deinit 不能碰隔離狀態；`transaction` 收敘述陣列而不是閉包，
  避免呼叫端的程式跨進 actor 讓交易涵蓋到別人的敘述。
- pid 鎖建檔用 `O_CREAT | O_EXCL`（先檢查再寫會讓兩個同時啟動的實例雙雙通過）；
  判斷擁有者還活著用 `kill(pid, 0)`，**`EPERM` 也算活著**；`release()` 要先確認
  檔案裡還是自己的 pid 才刪。
- 測試平行跑時，index out of range 會讓整個程序當掉，只看得到「有東西失敗」。
  驗收不要只 grep `✘`，要一起看 `Fatal error` 和測試總數；找不出來時用
  `swift test --no-parallel`。
- 「給人看的東西」靠想的決定不了。進度回報改了七次才定案，最後是看真實的 log
  才發現工具大多一秒內跑完、久的是等模型回應，前面做的工具細節全是白工。

## 開工前

```
swift build
swift test
swift format lint --recursive --strict Sources Tests
```
