# 交接

現況筆記。開發規範看 AGENT.md，專案說明看 README.md。
**改任何東西之前都要先用 ask 問過用戶**（AGENT.md 的硬規則）。

這份文件只寫「現在是什麼樣子」和「不看就會改錯的理由」。
某個功能當初為什麼那樣做，`git log` 的 commit 訊息裡有完整的來龍去脈。

更新時間：2026-12-09 晚上（初始化流程、一個服務商一個模型做到第 1 批）。

## 現況

### 做完的事

- **多模型切換**：同一段對話裡一輪換一個模型，跨閘道、跨 API 格式都接得上。設計和理由見
  `docs/schema.md`（設定檔、資料表、組請求的規則、參考了哪些專案），背景見 `docs/model-switching.md`，
  三家 API 的實際格式見 `docs/api/`。換模型前後實際送出的 JSON 見 `docs/api/model-switch-example.md`。
- **ChatGPT 訂閱登入**：provider 加 `"auth": "chatgpt"`，用 `judge login <代理人>` 走裝置碼登入，
  token 存在代理人資料夾的 `<provider id>.auth.json`。用的是 Codex CLI 的 OAuth 和
  `chatgpt.com/backend-api/codex/responses`，**不是公開的 API**，OpenAI 隨時可能改。
- **一輪出錯時留下系統備註**：HTTP 層重試都失敗、這一輪放棄時，除了傳「出錯了」給用戶，
  也在對話寫一則 user 角色的「[系統備註] 上一輪處理時出錯（HTTP 500），沒有做完。」，
  下一輪接手的模型才知道上一則訊息沒做完。理由見下面「不看就會改錯的」。
- **初始化流程**：資料夾裡沒有代理人時，`judge run` 在終端機問 bot token、名稱和主人的帳號編號，
  機器人上線後在 Telegram 打 `/init` 設定服務商（網址 → key → 選一個模型），設定完直接切換成正常模式。
- **一個服務商一個模型**（改到一半，見「下一步」1）：設定檔每個服務商只記現在用的一個模型；
  現在用哪一家不寫進設定檔，從對話紀錄推回來；`/providers` 換服務商。設計見 `docs/schema.md`。

### 實機驗證過的（2026-12-09）

兩個實機測試留在 repo 裡，都要設 `JUDGE_LIVE=1` 才跑（會打真的 API），平常的 `swift test` 會跳過：

```
JUDGE_LIVE=1 JUDGE_LIVE_RUNS=3 swift test --filter LiveCrossTest   # docs/tg-live-test.md 的 10 輪，連跑 3 次
JUDGE_LIVE=1 swift test --filter LiveSwitchRecordTest              # 錄 model-switch-example.md 的請求和回覆
```

用真的 `Agent`、資料庫、工具和 judge-dev 的設定檔，只把 Telegram 換成假的。

- `LiveCrossTest`（只用 mixroute 的 Claude / GPT / Gemini，Gemini 上場 5 次）連跑過三組、各 3 次：
  檔案和答案全對，沒有 400，各家互相接手工具紀錄、Gemini 連續兩輪、一次多個工具、ask 的交接都正常。
  碰到 500 時測試會重送同一段話，出錯備註都寫在對的位置，做到一半失敗的那次重送後也沒有重做。
- **Gemini 常不照指令用工具**：叫它用 `read_file` 讀檔，它常直接拿前面對話的數字回答；
  叫它用 ask，三次有兩次把問題寫成文字。這是模型行為，Claude 和 GPT 都會照做。
- 2026-12-08 跑過 5 個模型（含 linkai、chatgpt）的 21 輪交叉測試，同名模型換 provider 也沒被拒絕。
  那時 linkai 沒有遇到「帶推理呼叫工具、下一步要送回」的情況，所以沒發現下面的簽章問題。
- 用戶實際走完一次 ChatGPT 的 OAuth 登入，token 有效到 12/18。

### 已知問題

- **mixroute 的 Gemini 常回 500**（`failed to decode credentials file: invalid character 'i' in literal false`）：
  是 mixroute 讀不懂它自己存的 Google 憑證檔，用戶用 Postman 直接打也重現，只能請 mixroute 修。
  時好時壞，大概是背後其中一組上游帳號壞了；實測 Gemini 上場約 18 次會有 3～4 次。
  我們這邊 HTTP 層會先送 3 次，都失敗才回報出錯。
- **linkai 不認自己發出的推理簽章**：Claude 帶著推理呼叫工具後，下一步把推理原樣送回就回 400
  `Invalid signature in thinking block`，每次都這樣，重試也沒用。同樣的請求 mixroute 全部成功，
  關掉推理 linkai 也正常，所以是 linkai 的問題。**用戶決定不處理**；要繼續用 linkai 的話，
  把 config.json 裡 linkai 模型的 `thinking` 改成 `false`。細節和重現腳本見 `docs/api/linkai-thinking-signature.md`。
  不改的話，那段推理會一直留在對話裡，之後每次用 l-Claude 都會 400，要換模型或 `/new` 才脫身。

### 下一步（依序，動手前都先 ask）

用戶 2026-12-09 晚上排定的兩件事（第 3 批的程式寫好、測試通過，但還沒提交、也還沒在 Telegram 實際測過）：

1. **移除服務商**：
   - 放在 `/providers` 裡（跟「➕ 新增服務商」一樣，清單最下面加一顆按鈕，選要移除哪一家）
   - 移除後，正在用那家的聊天室改用陣列裡的第一個
   - 移除的是最後一家時，回到初始化流程（設定模式），用戶要用 `/init` 重新設定。
     現在設定模式只在啟動時進入，程式跑著的時候要能從正常模式切回設定模式，這段要想怎麼做
   - 設定模式收到訊息時的回覆改成：「這個代理人還沒設定模型，暫時不能對話。請先用 /init 做初始化設定。」
     （現在是 `AgentSetup.notReadyReply`：「這個代理人還沒設定模型。打 /init 開始設定。」）
2. **ChatGPT 訂閱制**：`/init` 和「➕ 新增服務商」現在只能加「網址 + key」的服務商。
   要能在 Telegram 上加 ChatGPT 訂閱（`auth: chatgpt`，OAuth 裝置碼登入，現在只能手寫設定檔再跑 `judge login`）。
   它沒有 `/v1/models`，`/models` 也列不出它的模型，模型清單要另外想辦法（例如寫死幾個、或讓用戶輸入）

以下是「一個服務商一個模型」重構的紀錄：

1. **把「一個服務商一個模型」做完**，用戶要分三批、每批都實機測過：
   - 第 1 批（做完、已提交）：設定檔新格式、現在用哪家的規則、`/model` 改名 `/providers`、`/init` 改單選
   - 第 2 批（做完、已提交）：`/models`，列出現在這家的模型（即時問 `/v1/models`），單選後用按鈕問推理設定
        （anthropic 問 thinking 開關和 effort；openai、gemini 只問 effort；每題都有「預設」＝不寫），
     存進 config.json、換掉 `ModelSelection` 裡那家的用戶端（`replace`），下一輪生效。
     同時做了「同一個聊天室同時只有一則能選」的通則，設定模式改走 `TelegramChannel`（見「刻意這樣設計的」）
     正常模式的選單是 `Channel.sendMenu`：按鈕 data 以「指令名:」開頭，按下去以 `IncomingMessage.menu`
     交回給開選單的指令（`ChatCommand.press`），不經過模型；選單狀態存在 `MenuStates`
   - 第 3 批（做完，用戶還沒實機測）：`/providers` 清單最下面「➕ 新增服務商」（`/providers add`），跟 `/init`
     共用 `InitFlow`；`/init` 和新增服務商選完模型都接著問推理設定（共用 `ModelsFlow`）。
     新增途中用戶打的網址和 key 不送給模型：指令用 `CommandContext.expectInput` 登記在等回答，
     `Agent` 把打字交給它（`ChatCommand.receive`），用戶下了任何指令就取消。id 重複時加數字（`mixroute2`）
   - 「不能關推理」的 400 翻成白話（`TurnRunner.explain`）
   - `LiveCrossTest` 改寫：不讀設定檔的模型，用代理人 .env 的 mixroute key 自己組出三個模型；
     代理人資料夾預設 `judge`，`JUDGE_LIVE_AGENT` 可以換。改寫後還沒實際跑過
   - **移除服務商**：用戶說先不做
2. Telegram 實機跑一輪（`/providers`、`/resume` 跟著換服務商、重啟接回）。也還沒測過「出錯後換模型、說繼續」。
3. 從下面「路線圖」挑下一件做。Claude 建議先做「可靠性」裡的小改進，最推薦「合併的用戶訊息之間加分隔」；
   用戶還沒決定。
4. ChatGPT 端點沒有命中 prompt cache（實測快取一直是 0）。pi 有帶 `prompt_cache_key`，並把 system prompt
   放進開頭的 developer 項目（說 `instructions` 會被接在 input 後面、打斷快取）。訂閱不另外計費，
   但可能比較快吃掉額度。
5. 小修：`stop_reason` 的 `refusal`、`model_context_window_exceeded` 現在都變成 `.other`，
   要給用戶看得懂的訊息；mixroute 模型名稱打錯回 503（`code: model_not_found`），會被重試 3 次。

還沒驗到、但不急的：ChatGPT token 過期後自動換新（要等 12/18，或手動改 `expiresAt` 測）；
ChatGPT 額度用完的錯誤實際長怎樣。

### 本機環境

- 現在的代理人是 `.judge/judge/`（用 `/init` 建的）：`config.json` 是新格式，`mixroute`（GPT，effort medium）
  和 `linkai`（Claude，thinking false，避開 linkai 的簽章問題），`.env` 有兩家的 key 和 Telegram token。
  原本的 `judge-dev` 用戶已經備份後刪掉（舊格式，新程式讀不了）。
- 用戶用 Xcode 跑：Arguments Passed On Launch **一列一個參數**，啟動是 `run`（只有一個代理人時可以不寫名稱），
  登入是 `login`、代理人名稱兩列。
- Homebrew 裝的 `judge` 還是舊版（`judge <代理人>` 的寫法），升級後要改打 `judge run <代理人>`。
- 讀檔和跑指令的工具擋不住 `.env` 和 `*.auth.json`：模型主動去讀的話讀得到。這是現有的設計，還沒處理。
- 參考專案的原始碼淺複製在 `/tmp/oss-research/`（pi-mono、opencode、codex、crush、cline、goose、Vercel ai），
  Hermes 在 `~/workspace/hermes-agent`。只讀不執行。`/tmp` 重開機會清掉，要用再 clone。

### mixroute 跟官方規格的差異

2026-12-07 拿 Anthropic SDK 的型別和 `openai-openapi` 的規格比對 mixroute 的實際回應：

- 成功回應跟官方一致，我們的解析換到官方不會壞。
- mixroute 背後是 Microsoft Foundry / Azure（回應標頭有 `azureai-*`、`x-ms-region`）。
- 錯誤回應：`error.type` 是 `"<nil>"`，訊息裡部分路徑被遮成 `***`；閘道自己產生的錯誤
  （401、模型不存在）是 `mixroute_error` 格式。我們目前不讀 `error.type`，沒影響。
- 打錯的欄位、參數會被默默忽略（官方回 400），所以不能拿 mixroute 驗證拼字。
- 速率限制標頭是 Azure 格式，沒有 `anthropic-ratelimit-*`。
- /responses 多了 `content_filters`；回應被截斷時 `usage.output_tokens` 是 0。
- 公司的 key 屬於 vip8 分組，只開了 Anthropic、OpenAI、Google 三家（Grok 等要另外申請）。
- Gemini 原生要走 `/v1/models/{model}:generateContent`；`/v1beta` 會回
  `failed to decode credentials file`。`/v1` 也常回同一個 500（見上面的「已知問題」），偶爾 429，每步要 5～70 秒。
- **沒驗證到**：mixroute /messages 的上下文超長錯誤長怎樣，所以 `isContextTooLong`
  在 mixroute 上能不能抓到還不確定；prompt caching 在 mixroute 上有沒有真的命中。

## 現在到哪了

Swift 版可以實際跑：Telegram 收訊息 → 模型（Anthropic、OpenAI Responses、Gemini）→ 工具迴圈 → 回覆，
對話存 SQLite，重啟接得回來。測試全綠，lint 乾淨。

- **模組**：`Foundry` / `HTTPKit` / `SQLiteKit`（通用）、`AnthropicKit` / `OpenAIKit` / `GeminiKit` / `TelegramKit`（SDK）、
  `JudgeKit`（Core / Adapters / Runtime / Tools / Commands）、`JudgeCLI`。
- **Agent 的分工**：`Agent` 只決定訊息要排隊、併批還是中止；一輪推論是 `TurnRunner`、
  指令是 `Commands/` 裡各自的 `ChatCommand`、對話狀態和存取是 `Conversations`、
  分批是 `Inbox`、每個聊天室依序處理是 `ChatQueue`。`TurnRunner` 透過 `TurnHost`
  協定跟 Agent 要插話和「可被新訊息中止的模型請求」，不認識佇列。
- **設定**：`.judge/<名稱>/` 的 `config.json` + `.env` + `IDENTITY.md` + `judge.db`，
  用 ChatGPT 登入的話還有 `<provider id>.auth.json`。
  `config.json` 的 `providers` 列出服務商，每家只記現在用的一個模型（`model`、`api` 和參數寫在同一層）；
  key 照 provider id 找 `<ID>_API_KEY`，`auth: chatgpt` 的 provider 不用 key。
- **換服務商**：`/providers` 換的是聊天室目前的服務商（`ModelSelection`），一輪開始時才讀。
  不寫進設定檔：冷啟動和 `/resume` 用那段對話最後一則回覆的服務商，`/new` 沿用，第一次用第一家。
  每則 assistant 訊息記 provider、模型和原文（`messages.raw`）。
- **對話**：每個聊天室一段進行中的對話，同一聊天室排隊處理，步數上限（預設 30）到了停下來
  附「繼續」按鈕。訊息即時寫入資料庫，讀回來會修復成 API 接受的形狀。
  一輪出錯（HTTP 層重試都失敗）就結束，做完的步驟留著，再寫一則系統備註讓下一輪的模型知道。
- **一輪的分工**：`TurnRunner.run` 只管一輪的開始、結束和出錯；`runSteps` 的每一步都是
  「寫入新來的用戶訊息 → 送出 → 收到回覆、寫入 → 跑工具、寫入結果」，第一則訊息和中途插話走同一條路。
- **指令**：`/new`、`/resume`、`/rename`、`/providers`、`/models`、`/status`，啟動時註冊成 Telegram 的指令選單。
  設定模式（還沒有模型）只有 `/init`。
- **命令列**：`judge run [代理人]` 啟動（只有一個代理人時可以省略名稱，好幾個就要指定；一個都沒有時在終端機問 bot token、名稱和主人的 Telegram 帳號編號，建立 `.judge/<名稱>/` 後機器人上線；還沒設定模型的代理人進入設定模式，在 Telegram 打 `/init` 設定服務商網址、key、選一個模型，完成後直接切換成正常模式、不用重啟。初始化流程都在 `AgentSetup`（含 AgentSetup+Telegram.swift），單選清單是 `MenuPicker`；複選的 `MenuChecklist` 目前沒用到，用戶要留著。兩個都在 JudgeKit/Adapters，
  產生通用的 `MenuButton`，設定模式自己轉成 Telegram 的按鈕。TelegramKit 只放最單純的 API 呼叫，是用戶定的原則）、`judge login <代理人> [--provider <id>]` 登入 ChatGPT、`judge help`。
  一律要寫動作，舊的 `judge <代理人>` 不再接受。Xcode 的 Arguments Passed On Launch 一列一個參數。
- **工具**：讀檔、寫檔、改檔、跑指令、ask（inline 按鈕）。
- **推理**：模型的 `thinking`（只有 anthropic）和 `effort`，不寫就不送、交給模型預設。
  推理的摘要存進通用內容，簽章、加密推理在原文裡，同 provider、同模型時原樣送回，log 記前 80 字。
- **設定解析**：模型參數保留 JSON 型別，各 API 解成自己的結構（`AnthropicOptions`、`OpenAIOptions`、
  `GeminiOptions`）。型別不對或有清單外的 key 都在啟動時報錯。
- **狀態訊息**：推論期間顯示步驟和經過秒數，掛一顆 [⏹ 停止]，收工時改成完成／上限／出錯。
- **停止與插話**：停止按鈕中止整輪（推論 + 執行中的指令 + 同一步剩下的工具 + 排隊的訊息）；
  打字一律是插話，會併進下一次請求的上下文。Ctrl+C / SIGTERM 會先殺乾淨再退出。
- **佔用鎖**：同一個代理人只能跑一個（`judge.pid`），不同代理人可以並存。
- **log**：一輪推論一段，含時間、步數、token 用量、工具名稱與摘要。跟寫入有關的 log 都在寫完 db 之後才印，
  看到 `← 回應` 就代表那一步的回覆已經存好。
- **HTTP 重試**：所有對外請求都經過 `JSONClient.sendRaw`，最多送 3 次、間隔 2 秒和 4 秒，
  只重試 408、429、5xx 和連線錯誤，不讀 `Retry-After`。

## 路線圖

還沒做的事，由上往下做，同一段裡的項目可以分開 commit。TS 版（`~/workspace/Judge`）有對應實作可以參考。
「可靠性」和「之後可以考慮的功能」兩段是 2026-12-09 對照開源專案挑出來的，只留適合個人使用的；
參考專案的原始碼位置見「本機環境」。

### 上下文安全（優先度最高）

現在完全沒有 token 控制：不計量、不警告，爆了只收到一行原始錯誤，而且只能 `/new`。
長對話必定會撞到。

- 上限推斷：設定檔的 `contextWindow` → 模型名稱對照表 → 預設 200k。
  Anthropic 的 `GET /v1/models/{id}` 有 `max_input_tokens`，但閘道不一定實作，退路要留。
- 用量警告：超過 80% 提醒開新的一段，一段只提醒一次。`last_input_tokens` 已經拿掉（換模型後各家算法不同），
  要做的話以「這次請求回報的用量」為準，不要存進 sessions。
- 爆掉時講清楚：辨識 context too long，從訊息反推實際上限，告訴用戶怎麼改設定。
- `/resume` 擋下裝不下的舊對話。

做完這段才適合考慮壓縮或摘要。

### 可靠性（小改進）

都是改動不大、讓現有功能更穩的事。

- **合併的用戶訊息之間加分隔**：連續的用戶訊息現在直接黏成一則、中間什麼都沒有
  （出錯後的下一則、一次傳好幾則、插話接在工具結果後面）。f2 那次「要」跟下一句黏成「要先讀取…」
  就是這樣被誤讀的。Hermes 用空行分開，Crush、Hermes 還會在中途插話前加標記
  （「你工作時用戶傳來的」）。開源專案裡只有 Goose 跟我們一樣什麼都不加。
- **讀 `Retry-After`、間隔加隨機**：除了我們，查過的每一家都讀服務商給的等待秒數（通常設上限 60 秒～15 分鐘），
  多數會在間隔上加一點隨機誤差。改 `RetryPolicy` 就好。
- **空回覆先自動重試**：現在直接結束這一輪、db 不留紀錄。Goose 會補一句「模型回了空的，再試一次」
  最多 3 次，Cline 先默默重試、OpenCode 撞到 `max_tokens` 會自動續寫。順便辨識 `stop_reason: refusal`
  （TS 版會寫一則 assistant 訊息維持交替，見下面「零碎的」）。
- **簽章被拒時拿掉推理重試**（linkai 的情況）：Goose 和 Hermes 收到 `Invalid signature` 的 400
  會拿掉推理再送一次；Hermes 還記住被拒的推理以後不送，而且對不認識的 Anthropic 相容閘道一律不送推理。
  用戶目前決定不處理 linkai，這項排在最後。
- **出錯時自動換備用模型**：Hermes 在重試都失敗後會換設定好的備用 provider 接手。
  可以解決 mixroute Gemini 500 要用戶手動換模型的問題。要先想清楚備用模型怎麼設定、要不要告訴用戶換了。

### 推理內容（thinking / reasoning）

設定、送回、跨模型切換都做好了（見 README 和 `docs/schema.md`）。

還沒做的：

- 推理文字只寫進 log，不顯示在 Telegram。要改成顯示的話先想清楚版面。
- `openai-compatible`（/chat/completions）名稱保留、沒實作：通用端點送不回推理，
  各閘道的擴充也不一致。真的要接只有這種端點的服務時再做。
- Gemini 路徑版本寫死 `/v1`（為了 mixroute）。接 Google 官方時可能要讓版本可以設定。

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

- 自動命名：目前標題是第一則訊息的前 40 字，`/resume` 清單會是一排雷同的句子。
  `SessionTitle.request(for:)` 可以直接用。用戶傾向「自動取一次，不滿意再 `/rename`」。
- 新增第二個代理人：還沒討論（用戶的問題 2）。`judge run` 只在一個代理人都沒有時才走初始化流程。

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

### 之後可以考慮的功能

用手機透過 Telegram 用會比較有感的功能。

- **上下文壓縮**：對話太長時自動摘要前面的內容。pi、OpenCode、Codex、Hermes 都有。
  要等「上下文安全」做完。
- **傳照片給模型看**：Telegram 收到圖片就交給模型讀圖（Hermes 的 `vision_tools`、`gateway/run_inbound_media.py`）。
- **語音訊息轉文字**（Hermes 的 `gateway/run_inbound_transcription.py`）。
- **網路搜尋、讀網頁的工具**：現在只能讀寫本機檔案和跑指令（Hermes 的 `tools/web_tools.py`）。
- **排程任務**：定時提醒、每天固定做某件事（Hermes 的 `cron/`、`tools/cronjob_tools.py`）。
- **搜尋以前的對話**：現在只能用 `/resume` 看最近 10 段（Hermes 的 `tools/session_search_tool.py`）。

### 明確不做的

- `/start`、`/help`：有白名單、只有用戶自己會用；指令選單已經註冊，打 `/` 就列得出說明。
- 串流回應：要改 `ModelClient` 協定和 SDK，影響面大，目前沒有強烈需求。
- 寫檔、跑指令的核准：等 `requestApproval` 做好才有基礎，而且會很吵，要再討論。
- 多層 judge 資料夾解析：只認執行位置的 `.judge`，找不到就報錯。刻意簡化。
- `@botname` 的剝除：私訊用不到。
- 多人協作看板、瀏覽器自動化、生成圖片和影片、技能市集、外掛系統、MCP：2026-12-09 對照開源專案時刻意不放進路線圖，對個人使用太重或用不到。

## 不看就會改錯的

### Anthropic Messages API

- **user / assistant 必須嚴格交替**，而工具結果也算 user。所以緊接在工具結果之後的真實
  用戶訊息只能**併進那一則**，不能自己插在中間——插話之所以在每一步開頭接走
  （`TurnRunner.runSteps` 迴圈的開頭），就是因為那一刻上下文保證完整。
  不能改到一步的結尾接：最後一步接走的訊息沒有下一步可以寫，會不見。
- 連續的用戶訊息在記憶體裡合併成一則，資料庫分開存，讀回來時再合併（`SessionStore.repaired`）。
- 一輪出錯時不丟棄整輪，用 `Conversations.repair` 把半截的工具呼叫補成「中斷」，
  **再**寫出錯的系統備註（順序反過來，備註會併進半截的工具呼叫裡）。
- **出錯備註是 user 角色、會送給模型，這點跟開源專案都不一樣**：Hermes、Goose 也會存一筆失敗紀錄，
  但只給人看、送請求前拿掉；pi、Codex、Crush 只顯示在畫面上；pi、OpenCode、Cline 改成自動重試整步。
  我們刻意送給模型，因為不送的話，下一輪只能靠模型自己從前後文猜上一件事有沒有做完（f2 那次就猜錯了）。
  備註只寫事實和錯誤種類（`TurnRunner.failureKind`），不叫模型補做、不放回應本文。
  用 user 角色是因為 Messages API 的對話中間沒有 system 角色，寫成 assistant 模型會以為是自己說的。
- **紀錄裡有工具呼叫就一定要附工具定義**。`/rename` 的取名請求因此不帶對話本身，
  它是獨立於對話之外的一次性請求，問答都不寫進紀錄。
- 快取斷點標在 system 和**最後兩則**用戶訊息：最後一則讓下次讀得到，倒數第二則確保這次
  命中上次寫入的（Anthropic 只往回找 20 個 block）。
- 一次性請求要設 `ModelRequest.cachePrompt = false`：寫進去的快取永遠不會被讀到，
  卻要付 1.25 倍寫入費。**判斷「是不是一次性」的是呼叫端，轉接器不要從 `tools.isEmpty` 去猜。**
- **推理（thinking）在 mixroute + claude-opus-5 上的實測行為**（2026-12-07，curl 直打）：
  - 舊寫法 `{type: "enabled", budget_tokens}` 回 400，要用 `adaptive` / `disabled` 加 `output_config.effort`。
  - 不送 `thinking` 也會推理；`display` 預設 omitted，推理文字是空字串但有 `signature`。
  - 工具迴圈中拿掉推理塊、或關掉推理時帶著舊推理塊，都回 200。所以送回是為了讓模型
    讀到自己之前的推理（`input_tokens` 看得出有被讀進去），不是為了避免 400。
  - 改推理摘要文字不會被擋；改 `signature` 回 400。簽章一定要原樣保存。
  - 換服務商時別家的推理一定要濾掉（簽章只有原廠認得），所以每則 assistant 訊息都標 provider id 和模型。
  - 2026-12-09 再測一次：第二步完全不帶推理，mixroute 9 次全部成功。三步迴圈裡簽章怎麼來回見
    `docs/api/anthropic-messages.md`。linkai 是例外，見「已知問題」。

### 多模型

- **原文和通用內容要一一對應**：`raw[i]` 對應 `content[i]`。轉接器收回覆時，略過某個區塊就要連
  原文一起略過；讀回來合併連續同角色的訊息時，原文跟著接（`Message.merge`），
  來源不同就整則退回通用格式。長度對不上時 `rawBlocks` 不給原文，寧可用通用格式。
- **別家的推理不要轉成文字送出**：新模型會以為那是自己說過的話。直接丟掉（pi、OpenCode 的做法）。
- **`JSONValue` 自己也吃 `nil` 字面值**：在 `[JSONValue?]` 的地方寫 `cond ? nil : x`，
  `nil` 會變成 `JSONValue.null` 而不是「沒有原文」，要寫 `JSONValue?.none`。
- **OpenAI**：`store: false`，每次送完整歷史；原文送回時拿掉項目 `id`。拿掉的理由是「帶著可能被拒絕」，
  我們沒實測過帶著會怎樣；開源專案多數保留推理項目的 `rs_` id 也能用，所以兩種都可行，現在的做法實測沒問題、不用改。
  工具參數是 JSON **字串**；沒有停止原因欄位，有 `function_call` 就是要用工具。
- **Gemini**：`thoughtSignature` 附在 part 上、不是獨立區塊，掛著簽章的空文字也要留；
  呼叫工具時 `finishReason` 也是 `STOP`；工具結果要帶工具名稱。**每個**沒簽章的工具呼叫都補
  `skip_thought_signature_validator`，不能只補「這一輪」的：用戶的話跟 ask 的工具結果併成一則時，
  Gemini 會把上一輪也算進工具迴圈（實測過，會回 400）。
- **模型名稱用設定檔的值**，不用回覆裡回傳的：比對原文能不能用時拿的是設定檔的值。

### ChatGPT 訂閱

- **一定要串流**，而且最後的 `response.completed` 裡 `output` 可能是空的：完整的項目要從
  `response.output_item.done` 收（`OpenAIStream`，Hermes 的做法）；加密推理只出現在 completed 裡時要補回去。
- **每次換新 token 都會拿到新的 refresh token**，舊的可能就不能用了：換完要馬上存回檔案，
  同時好幾個請求要換新時只換一次（`ChatGPTSession.refreshed`）。
- 被拒絕（401）時先重讀 token 檔：用戶可能在 judge 跑著的時候重新登入過，有新的就直接用，不用去換。
- 換 token 的表單要自己編碼：`URLComponents` 不編碼 `+`，表單會把 `+` 當成空白，token 就壞了。
- 登入用裝置碼（`auth.openai.com/codex/device`），不用在本機開網頁伺服器接回呼。
- ChatGPT 登入只能配 `api: openai` 的模型。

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

- **同一個聊天室同時只有一則能選**（用戶定的通則：不讓用戶按到之前的東西）。只在 `TelegramChannel`
  一個地方做（`LatestPrompt` 和 `settlePendingPrompt`），其他地方不要自己收按鈕：記住目前能選的那一則
  （ask 這類問題，或 `/models`、`/init` 這類選單），用戶打字、下別的指令，或是又送出新的選項時，
  之前那則收掉按鈕、接上「已處理」；真的按下選項才接「✅ 選的內容」。說明文字只有這兩種，是用戶定的。
  已經收掉的選單，指令再改寫也不會把按鈕加回去。
- **設定模式也走 `TelegramChannel`**：`/init` 用 `sendMenu` 和 `channel.start`，白名單和收按鈕都交給它。
  交接給正常模式時不另外跟 Telegram 確認訊息處理完了：最後那次按鈕被正常模式再收到時，
  它不是目前的選單，只會接上「已處理」，不會交給指令或模型。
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
