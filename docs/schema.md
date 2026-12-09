# 多模型切換：設定檔與資料表設計

2026-12-08 定案，2026-12-09 設定檔改成一個服務商一個模型。目標是同一段對話裡可以一輪換一個模型，而且不同的模型可以來自不同的閘道和 API 格式，換完上下文還接得上。背景見 `docs/model-switching.md`，三家 API 的實際格式見 `docs/api/`。

## 設定檔

2026-12-09 改成「一個服務商一個模型」。`providers` 陣列的每一項是一個服務商（一組網址加一把 key），加上它**現在用的那一個模型**和模型的參數，都寫在同一層：

```json
{
  "providers": [
    { "id": "mixroute", "baseURL": "https://api.mixroute.ai",
      "model": "gpt-6.1-sol", "api": "openai", "effort": "medium" },
    { "id": "linkai", "baseURL": "https://linkai.llc",
      "model": "claude-opus-5", "api": "anthropic", "thinking": false }
  ],
  "channel": { "id": "telegram", "settings": { "allowedUserIds": "…" } },
  "maxSteps": 30
}
```

- **`id`**：服務商的名稱，要唯一。資料庫記錄「這則是誰產生的」用的就是它，判斷「現在用哪一家」也靠它。
- **key**：照 `id` 去 `.env` 找 `<ID 大寫>_API_KEY`，例如 `MIXROUTE_API_KEY`。
- **`model`**：這個服務商現在用的模型。要換模型就是改這一欄（之後由 `/models` 改）；要用別家的模型就換服務商。
- **`api`**：這個模型走哪種 API 格式，一定要明寫，不從模型名稱推。名稱不可靠：同一個模型在不同閘道名稱不同，閘道也可以替模型取任何別名。pi 也是每個模型明寫 `api`。用 `/init` 設定時由程式判斷（判斷不出來就問用戶）後寫進來，用戶不用自己填。可以填：
  - `anthropic`：`/v1/messages`
  - `openai`：`/v1/responses`
  - `gemini`：`/v1/models/{model}:generateContent`。mixroute 要用 `/v1`，它的 `/v1beta` 會出錯；之後接 Google 官方時再看要不要讓版本可以設定。
  - `openai-compatible`：`/v1/chat/completions`。名稱先保留，**這次不實作**，填了會在啟動時報「還不支援」。理由見 HANDOFF：通用端點送不回推理。
- **其他欄位**（`thinking`、`effort`…）：都是模型的參數。各 `api` 能填的不同，填錯或填了不認得的 key 都在啟動時報錯。
- **沒有「現在用哪一家」的欄位**：從對話紀錄推回來，見下一節。

## 換服務商（/providers）

現在用哪個服務商跟著**聊天室**，不寫進設定檔，從對話紀錄推回來：

- **`/providers`**：列出設定檔裡的服務商當按鈕（按鈕上是「服務商 / 它現在用的模型」），▶ 標目前用的。按下去等於送出 `/providers 編號`。
- **下一輪開始生效**：模型正在跑的時候，指令會排在那一輪後面，不會換到一半。
- **冷啟動、`/resume`**：接回或切回的那段對話，往回找最後一則模型回覆（用戶訊息不算），用它的服務商（`ModelSelection.follow`）。
- **`/new`**：沿用現在的。
- **第一次用**（還沒有任何回覆）、或那家服務商已經從設定檔拿掉：用第一個。
- **已知的取捨**：切換了但還沒聊就重啟，會回到原本那家（db 裡最後一則回覆還是它的）。用戶接受。
- **`/status`**：顯示這個聊天室目前用的服務商和模型。
- **`/rename`**：請模型取名時，用這個聊天室目前的服務商。

## 原則

- **通用和原文分開存**：每則訊息存一份通用格式（任何模型都能用），再另存一份當時 API 回覆的原文（保留完整脈絡）。
- **組請求時逐則決定**：assistant 訊息的 provider 和模型跟這次要用的一樣，就用原文；不一樣，就用通用格式轉。所以同一份請求裡，有的訊息用原文、有的用通用格式。
- **別家的推理直接丟掉**：不轉成文字送出，否則新模型會以為那是自己說過的話。
- **不需要的就不存**：用不到的欄位不留。

## sessions

```sql
CREATE TABLE sessions (
  id          TEXT PRIMARY KEY,
  chat_id     TEXT NOT NULL,
  title       TEXT NOT NULL,
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL
);
```

- **`id`**：我們自己產生的，格式像 `20261208-153012-a3f1`（`SessionStore.makeID`），排序就是時間順序。各家 API 都沒有 session 的概念。
- **`chat_id`**：哪個 Telegram 聊天室。
- **`title`**：對話標題，`/resume` 列表會顯示，`/rename` 可以改。
- **`created_at`、`updated_at`**：Unix time 毫秒。`/resume` 用 `updated_at` 排序。

拿掉的欄位：

- `model`：模型跟著聊天室、只存在記憶體（見「換模型」），不存在對話段落上。每則訊息是誰產生的，記在 `messages`。
- `message_count`：程式裡沒有任何地方讀它。則數要的話，從讀出來的歷史算。
- `last_input_tokens`：各家算 token 的方式不同，換模型後就不準，很難算對。`/status` 的 token 那一行也一起拿掉。

## messages

```sql
CREATE TABLE messages (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  session_id  TEXT NOT NULL REFERENCES sessions (id),
  role        TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
  content     TEXT NOT NULL,
  raw         TEXT,
  provider    TEXT,
  model       TEXT,
  created_at  INTEGER NOT NULL
);
```

- **`id`**：我們自己的流水號，也是訊息的順序。跟各家回覆裡的 id（`msg_…`、`resp_…`、`responseId`）無關。那些 id 只寫進 log，出問題找服務商時用。
- **`session_id`**：屬於哪段對話。
- **`role`**：見下面「role 怎麼決定」。
- **`content`**：通用區塊的 JSON 陣列，見下面「通用區塊」。
- **`raw`**：每個區塊當時的原文，JSON 陣列，`raw[i]` 對應 `content[i]`。user 訊息是 NULL。見下面「原文」。
- **`provider`、`model`**：產生這則的 provider `id` 和模型（設定檔裡的值）。user 訊息是 NULL。`model` 用我們請求時送出的名稱，不用回覆裡回傳的，因為判斷「是不是同一個模型」時，是拿設定檔的值來比對。
- **`created_at`**：存進資料庫的時間，Unix time 毫秒。

不存的東西：

- **停止原因**（stop_reason）：組請求用不到。修復歷史是直接檢查工具呼叫有沒有對應的結果，不需要它。
- **token 用量**：跟接上下文無關。
- **原本的 `block_extras` 表**：由 `raw` 欄位取代。原文跟訊息是一對一，不需要另開一張表。

### role 怎麼決定

從模型的角度分：**模型產生的是 `assistant`，不是模型產生的都是 `user`**。

- 你在 Telegram 打的字 → `user`
- 工具執行的結果 → `user`，即使不是你親手打的
- API 回覆 → `assistant`

一次回覆不管有幾個區塊，例如推理加上三個工具呼叫，都存成**一則** assistant。同一步的所有工具結果合成**一則** user（`Message.toolResults`）。OpenAI Responses 的回覆沒有在最外層標 role，但回覆一定是模型產生的，所以一樣是 assistant。

資料庫裡**不保證** user / assistant 交替，例如插話、按停止、跑到一半當機都會打破交替。讀回來時 `SessionStore.repaired` 會修成 API 接受的形狀：丟掉孤兒工具結果、合併連續同角色的訊息、幫沒有結果的工具呼叫補上「中斷」。

### 通用區塊

各家的回覆收到後，先轉成通用區塊才存；送出時再從通用區塊轉成目標那家的格式。每家一個轉接器，負責雙向轉換。

四種區塊，JSON 長這樣：

```json
{"type": "text", "text": "台北現在下小雨…"}
{"type": "tool_call", "id": "toolu_01Ki…", "name": "get_weather", "input": {"city": "台北"}}
{"type": "tool_result", "call_id": "toolu_01Ki…", "content": "{\"temp_c\": 18}", "is_error": false}
{"type": "reasoning", "id": "rsn_8f3a…", "text": "18 的三次方是 5832…"}
```

- `text`：user、assistant 都會有。
- `tool_call`：只在 assistant。`input` 一律存成**物件**；GPT 給的是 JSON 字串，存之前先解析。
- `tool_result`：只在 user。`call_id` 對應 `tool_call.id`，`content` 一律是字串。
- `reasoning`：只在 assistant。`id` 是我們自己給的，`text` 是看得懂的推理摘要，可能是空字串。

各家怎麼轉成通用區塊（原則上一個原始區塊對應一個通用區塊）：

- **Claude**：`text` → text，`thinking` → reasoning，`tool_use` → tool_call
- **GPT**：`message` 項目 → text，`reasoning` 項目 → reasoning，`function_call` 項目 → tool_call
- **Gemini**：一般 `text` part → text，`thought: true` 的 part → reasoning，`functionCall` part → tool_call

工具呼叫的 id：Claude 用 `tool_use.id`（`toolu_…`）；GPT 用 `call_id`（`call_…`），**不是** `fc_…` 那個項目 id；Gemini 用 `functionCall.id`，沒給的話我們自己產生。

### 原文（raw）

- 存**那個區塊當時的完整原文**，例如 Claude 的整個 `thinking` 區塊（含簽章）、GPT 的整個 `reasoning` 項目（含 id、摘要、加密內容）、Gemini 的整個 `functionCall` part（含 `thoughtSignature`）。
- 回覆裡跟內容無關的部分不存，例如 usage、回覆 id、把請求參數回傳一次的欄位。
- 欄位只是 TEXT 裡放 JSON，存多存少都不用改資料表。之後要調整存什麼，只要改轉接器。
- 組請求時，由目標那家的轉接器決定要從原文拿哪些欄位，不一定整段原樣送。例如 GPT 的項目 `id` 在某些情況下要拿掉（Hermes 和 Pydantic AI 都這樣處理）。

## 程式裡的型別

通用區塊在程式裡是固定的型別，現有的 `Core/Model.swift` 不用改：

```swift
enum ContentBlock {
    case text(String)
    case toolCall(ToolCall)        // id, name, input
    case toolResult(ToolResult)    // callID, content, isError
    case reasoning(Reasoning)      // id, text
}
```

`Message` 加三個欄位：

```swift
struct Message {
    var role: Role
    var content: [ContentBlock]
    var raw: [JSONValue?]?         // 跟 content 一一對應，user 訊息是 nil
    var provider: String?
    var model: String?
}
```

- `raw` 維持一般的 JSON 值（`JSONValue`），**不**定義成固定結構。每家的原文不一樣，只有那家的轉接器知道怎麼解讀。
- `Reasoning.extra` 和 `BlockExtra` 拿掉，由 `Message.raw` 取代。

## 組請求的規則

逐則處理歷史：

1. **user 訊息**：用 `content` 轉成目標格式。
2. **assistant 訊息，`provider` 和 `model` 都跟這次一樣**：用 `raw`，由轉接器決定拿哪些欄位。
3. **assistant 訊息，不一樣**：用 `content` 轉。`reasoning` 區塊整個不送；text、tool_call 照送。

轉接器還要處理各家的規則：

- **Claude**：user / assistant 必須交替；`tool_use.id` 只允許英數字、`_`、`-`，別家的 id 要把其他字元換成 `_`，並限制在 64 字以內，`tool_result` 那邊用同樣規則轉（pi、OpenCode 都這樣做）。
- **GPT**：工具結果要拆成獨立的 `function_call_output` 項目。
- **Gemini**：`thoughtSignature` 要放回原本那個 part 上；同一輪裡第一個工具呼叫沒有簽章會被拒絕，別家產生的工具呼叫要用 Google 文件給的假簽章 `skip_thought_signature_validator` 頂替（Goose、Pydantic AI 都這樣做）。

## 參考了誰

查了九個支援多家模型的專案：Pydantic AI、Vercel AI SDK、Hermes、pi、OpenCode、Crush、Cline、Goose、OpenHands。

- **沒有人存整則回覆來原樣重送**。
- 大多數把專屬資料掛在**每個區塊**上，也就是我們的 `raw[i]`。
- 大多數在每則 assistant 訊息記 **provider 和模型**（Pydantic AI、pi、OpenCode、Crush、Cline、Goose）；Hermes、OpenHands 沒記。
- 送回的條件，pi 和 OpenCode 跟我們一樣是 **provider 和模型都相同**，別家的推理丟掉。
- 不一樣的地方：他們大多只存送回去會用到的欄位，我們存整個區塊的原文，保留得更完整。

## 實作順序

一步做完、測試通過再做下一步：

1. 資料表：時間改成 Unix time 毫秒；`sessions` 拿掉 `model`、`message_count`、`last_input_tokens`；`messages` 加 `provider`、`model`、`raw`；`block_extras` 表和 `BlockExtra` 拿掉，Anthropic 轉接器改用 `raw`
2. 設定檔改成 `providers` 陣列，每個聊天室在記憶體裡記目前的模型
3. 新的 SDK：`OpenAIKit`（Responses）、`GeminiKit`（generateContent），照 AGENT.md 的規定，不認識 Judge
4. OpenAI、Gemini 轉接器
5. `/model` 指令；`/status` 改印聊天室目前的模型、拿掉 token 那一行；`/rename` 用目前的模型

舊的 `judge.db` 不做遷移，用戶已經刪掉，新版啟動時會建新的。
