# 多輪切換模型：上下文怎麼接回去

2026-12-08 用 Hermes Agent 實測，再對照它的原始碼和資料庫整理。

## 結論

同一個 session 裡，每一輪結束後換模型，三家（Claude、GPT、Gemini）不管怎麼來回換，上下文都接得上。

做法是：db 只存一種**通用格式**，每家的**專屬資料**另外放。組請求時，通用部分全部翻成目標模型的格式照送；專屬部分只有「同一家、同一個模型」才送，其他一律不送。

換模型一定會掉東西：前一個模型的推理（為什麼這樣做）會不見，只剩下說過的話、呼叫過的工具、工具的結果。實測下來這不影響接續，因為重要的資訊都在這些通用內容裡。

## 實測

### 環境

Hermes 跑在 docker，三家都經過 mixroute，都設成 Hermes 的 custom endpoint：

- Claude：`claude-opus-5-5`，Messages 格式（`/v1/messages`）
- GPT：`gpt-6.1-sol`，Responses 格式（`/v1/responses`）
- Gemini：`gemini-4-argon`，Chat Completions 格式（`/v1/chat/completions`）

Gemini 沒有用原生格式，因為 Hermes 的原生 Gemini 用戶端只認 Google 官方網域，經過閘道一律改走 OpenAI 相容格式（`agent/gemini_urls.py:62`）。

### 單一模型：三輪、每輪十幾步

每家各開一個 session 連跑三輪，每輪規定一步只能呼叫一個工具，三輪分別跑了 13～16、13～14、22～23 步。三家都沒有出錯，計算結果全對。

### 換模型：七輪、三家輪流

同一個 session 跑七輪，順序是 **Claude → GPT → Gemini → Claude → Gemini → GPT → Claude**，六種換法都出現一次。每輪 8～23 步，總共 224 則訊息。

用來檢查上下文的設計：

- **只存在對話裡的資訊**：第 1 輪給一個暗號，規定不能寫進檔案。第 2～7 輪每個模型都要說出來。
- **憑記憶回答前幾輪的數字**：先憑記憶說，再讀檔核對。
- **接著別人的工作做**：每輪都要用到前一輪別家模型產生的檔案。
- **最後一輪先不用工具回顧全部**，再讀檔核對。

結果：

- 暗號從第 2 輪到第 7 輪全部答對
- 三個總和（3025、2970、20）每次憑記憶都答對，讀檔核對也一致
- 檔案狀態全對，最後剩下哪些檔案、各是什麼內容也都答對
- 第 4 輪的 Claude 還記得第 2 輪 GPT「用 `python -c` 被擋、改用 `expr`」這種細節，代表別家的工具呼叫和結果都完整帶過來了
- 唯一一次錯誤是 mixroute 回了一次 500，重試就過，跟換模型無關

## Hermes 怎麼存

對話存在 `state.db` 的 `messages` 表，一列一則訊息。主體是 OpenAI Chat 的形狀：`role`、`content`、`tool_calls`、`tool_call_id`。

各家的專屬資料擠在同一張表的不同欄位，原封不動保留：

- **Claude**：`reasoning_details` 存完整的 `thinking` 區塊，含 `signature`
- **GPT**：`codex_reasoning_items` 存加密推理（`encrypted_content`），`codex_message_items` 存 Responses 原始的 output 項目（含 `msg_…` id、`phase`）
- **Gemini**：沒有獨立欄位，`thought_signature` 塞在 `tool_calls` JSON 裡每個工具呼叫的 `extra_content.google` 底下
- 另外還有 `reasoning`、`reasoning_content` 兩個欄位存推理的可讀文字

缺點：

- 每接一種新格式，就可能要再加一個欄位。`codex_*` 這種用服務商命名的欄位就是例子。
- 規則不一致：有的開欄位，有的塞進現有 JSON。
- **每則訊息沒有記錄是哪個模型產生的**。只有 GPT 的加密推理項目帶著發行者和模型的戳記。後果之一：第 7 輪的 Claude 回顧時懷疑前面「自稱 GPT、Gemini」的說法，因為它只看得到「目前是 Claude」。

## Hermes 怎麼組請求

每次呼叫都從 `messages` 這份統一紀錄，依當下模型的格式重新組一次。各家怎麼處理專屬資料：

- **Claude**（`agent/anthropic_message_convert.py` 的 `_manage_thinking_signatures`）：依網址把路線分成 native、third_party 等。mixroute 被判成 `third_party`（不認識的轉發站），所以歷史裡**所有** `thinking` 區塊每次都拿掉，連同一輪工具迴圈內自己剛產生的也一樣。只有 Anthropic 官方、Bedrock、Vertex 這類路線會送回簽章。
- **GPT**（`agent/codex_responses_adapter.py` 的 `_replay_reasoning_items`）：加密推理帶著發行者和模型的戳記，只送回給同一個發行者和模型。其他的不送，但留在 db，換回來還能用。
- **Gemini**（`agent/transports/chat_completions.py`）：模型名稱含 `gemini` 就把 `thought_signature` 送回去；其他家的推理欄位依路線拿掉。

這段是讀原始碼得到的，沒有抓實際送出的請求原文驗證。

另外注意：上面七輪測試裡，Claude 經過 mixroute 時推理從頭到尾都沒有送回去，連沒換模型的時候也是，上下文照樣接得上。

## 換模型會掉什麼

**會掉**

- 前一個模型的推理：Claude 的 thinking 和簽章、GPT 的加密推理、Gemini 的 thought signature
- 結果是新模型知道前面**做了什麼**，但不知道**為什麼這樣做**，除非原因有寫在回覆的文字裡
- 提示快取失效：換過去後的第一次請求要用全價重讀整段歷史

**不會掉**

- db 裡的資料都還在，換回原本的模型時，推理還能送回去
- 對話本身：文字、工具呼叫、工具結果

## 套用到 Judge-Swift：怎麼組請求

情境：第一輪 OpenAI 跑 10 步，第二輪 Gemini 跑 10 步，第三輪要組 Anthropic 的請求。

**1. 每一步都存成通用格式**

不管哪家跑的，存進 db 都長一樣：

```
user:      [text "幫我做 X"]
assistant: [reasoning "我先讀檔…", tool_call {id: call_a1, name: read_file, input: {...}}]
user:      [tool_result {call_id: call_a1, content: "…"}]
assistant: [tool_call {id: call_a2, ...}]
user:      [tool_result {call_id: call_a2, ...}]
...
assistant: [text "完成了"]
```

簽章、加密推理這些放 `block_extras`，標上 provider 和模型。

**2. 組 Anthropic 請求時，一個區塊一個區塊翻譯**

- `text` → `{"type": "text"}`
- `tool_call` → `{"type": "tool_use", "id", "name", "input"}`
- `tool_result` → `{"type": "tool_result", "tool_use_id", "content", "is_error"}`，放在 user 訊息裡
- `reasoning`：查 `block_extras`，provider 和模型都跟這次一樣，才連同簽章組成 `thinking` 區塊；不一樣就**整塊不送**

**3. 要注意的地方**

- **別家的推理不要改成文字送出**：如果把 Gemini 的推理摘要當成 `text` 塞進 assistant 訊息，Claude 會以為那是自己說過的話。直接丟掉。Hermes 也是這樣做。
- **工具呼叫的 id 照原樣用**：`call_…` 這類 id 直接當 `tool_use.id`，`tool_use` 和對應的 `tool_result` 用同一個值就好。Anthropic 只允許英數字、`_`、`-`，遇到其他字元要轉換，兩邊要用同樣的規則。
- **user / assistant 要交替**：最後一個工具結果後面緊接著使用者的新問題時，兩個都是 user，要合併成一則。
- **同一輪自己跑的步驟要帶推理**：第三輪 Claude 跑到第 2 步時，第 1 步是它自己產生的，provider 和模型都一樣，`thinking` 要連同簽章原樣送回。Anthropic 開延伸思考又用工具時會要求這樣做。

## 對 Judge-Swift schema 的建議

現在的設計方向跟 Hermes 一樣，而且比它乾淨：`messages.content` 放通用區塊（text、toolCall、toolResult、reasoning），專屬資料放獨立的 `block_extras` 表。之後接新的服務商，表結構不用改。

三家共通、該放 `messages.content` 的：文字、工具呼叫（id、名稱、參數）、工具結果（呼叫 id、內容、是否出錯）、推理的可讀文字、圖片。

各家專屬、該放 `block_extras` 的：Claude 的 `signature` 和 `redacted_thinking`、GPT 的 `encrypted_content` 和 Responses 項目 id（`fc_…`、`msg_…`）、Gemini 的 `thought_signature`。

建議補的地方：

1. **每則模型訊息記下 provider 和模型**。現在只有 `sessions.model`，換過模型後就不知道每一則是誰產生的。
2. **`block_extras` 要能掛在工具呼叫上**。Gemini 的 `thought_signature` 是附在工具呼叫上，不在推理區塊裡。用工具呼叫的 id 當 `block_id`，要確認程式沒有假設 extras 只屬於推理。
3. **工具呼叫的兩種 id 分開放**。Responses 的 `call_id` 是通用的（對應工具結果），`fc_…` 是 OpenAI 專屬的項目 id，放 extras。做 Responses 轉接器時一起處理。
4. **之後再加**：圖片區塊；每則訊息的停止原因和 token 用量。

第 1、2 項換模型時就會用到，建議優先做。

## 附：測試中遇到、但跟換模型無關的問題

- **mixroute（vip8 分組）只開了 Anthropic、OpenAI、Google 三家**，Grok 等其他家要另外申請
- **Gemini 不穩**：部分模型的 v1beta 線路回憑證錯誤（`failed to decode credentials file`），偶爾回 429 或 500，每步要 5～20 秒。原生格式要走 `/v1/models/{model}:generateContent`。
- **Hermes 不支援在一輪進行中換模型**：在一輪跑到一半時下 `/model`，這一輪照舊用原模型跑完，下一輪才換（`gateway/session_deferred_pick.py`）
