# Judge（Swift 版）

個人代理人程式。在 Telegram 跟它對話，它用大型語言模型回應。
替換身分（IDENTITY.md）就能組成不同用途的代理人。

對話時它可以用工具：讀檔、寫檔、改檔、在工作目錄跑 bash 指令。
工作目錄就是啟動 `judge` 的那個資料夾。

對話紀錄存在 SQLite，重啟會接回上次那段。`/new` 開新的一段，`/resume` 切回舊的。

同一段對話裡可以一輪換一個服務商（`/providers`），Claude、GPT、Gemini 之間來回換，上下文都接得上。

## 跑起來

```
swift run judge run <代理人名稱>   # 只有一個代理人時可以省略名稱
```

`judge help`（或 `-h`、`--help`）列出所有用法和可用的代理人。

執行位置底下要有 `.judge/<代理人名稱>/`，裡面放（`.judge` 底下的每個資料夾就是一個代理人，名稱不能用 `.` 開頭）：

- `config.json` — 用哪些模型和通訊軟體
- `.env` — API key、bot token（不要進版控）
- `IDENTITY.md` — 代理人的身分、人格、規則（可選）
- `judge.db` — 對話紀錄，自動建立（不要進版控）
- `judge.pid` — 執行中才有，防止同一個代理人同時跑兩個（不要進版控）

`config.json` 範例：

```json
{
  "providers": [
    {
      "id": "mixroute",
      "baseURL": "https://api.mixroute.ai",
      "model": "gpt-6.1-sol",
      "api": "openai",
      "effort": "medium"
    },
    {
      "id": "linkai",
      "baseURL": "https://linkai.llc",
      "model": "claude-opus-5",
      "api": "anthropic",
      "thinking": false
    }
  ],
  "channel": { "id": "telegram", "settings": { "allowedUserIds": "123456789" } },
  "maxSteps": 30
}
```

- `providers`：一個 provider 是一個服務商（網址加一把 key），加上它現在用的**一個**模型。`id` 不能重複。
  key 照 `id` 去 `.env` 找 `<ID 大寫>_API_KEY`，例如 `MIXROUTE_API_KEY`。
- 現在用哪個服務商不寫在這裡，從對話紀錄推回來：接回對話、`/resume` 切回舊對話時用那段最後一則回覆的服務商，
  `/new` 沿用現在的，第一次用（或那家已經拿掉）用第一個。用 `/providers` 換服務商。
- `model`：這個服務商現在用的模型。
- `auth`（可省略）：寫 `"chatgpt"` 就改用 ChatGPT 帳號（月費訂閱）登入，不用 key、`baseURL` 也可以省略，
  `api` 填 `openai`。登入見下面的「ChatGPT 訂閱」。
- `api`：這個模型走哪種 API 格式，一定要寫（用 `/init` 設定的話程式會自動判斷寫進來）：
  - `anthropic` — Anthropic Messages（`/v1/messages`）
  - `openai` — OpenAI Responses（`/v1/responses`）
  - `gemini` — Gemini 原生（`/v1/models/{model}:generateContent`）
  - `openai-compatible`（`/v1/chat/completions`）名稱保留、還不支援
- `maxSteps` 是一則訊息最多做幾輪推論（每輪可以呼叫工具），可以不寫，預設 30。

模型可以帶的參數，不寫就不送，交給模型用預設值：

- `thinking`（只有 `anthropic`）：`true` 開推理、`false` 關推理。注意 Opus 5 之後的模型不寫也會推理，
  要關得明確寫 `false`；有些模型（例如 Opus 5.5）不給關，寫 `false` 會被 API 拒絕。
- `effort`：推理力度，越高想得越多、花的 token 也越多。能填的值各家不同：
  - `anthropic`：`low`、`medium`、`high`、`xhigh`、`max`
  - `openai`：`none`、`minimal`、`low`、`medium`、`high`、`xhigh`
  - `gemini`：`minimal`、`low`、`medium`、`high`（對應 thinkingLevel）
- `promptCache`（只有 `anthropic`）：設 `false` 關掉 prompt caching 的斷點標記，不寫是開。
  OpenAI 和 Gemini 的快取是服務商自動做的。

推理摘要會寫進 log。推理會存進對話紀錄：同一個 provider 加同一個模型時原樣送回，
模型才讀得到自己之前怎麼想的；換了模型就只送對話內容，別家的推理不送。設計見 `docs/schema.md`。

### ChatGPT 訂閱

沒有 OpenAI API key、只有 ChatGPT 月費訂閱的話，用帳號登入：

```json
{ "id": "chatgpt", "auth": "chatgpt", "model": "gpt-6.1-sol", "api": "openai" }
```

```
judge login <代理人名稱>                     # 設定檔裡只有一個 auth 是 chatgpt 的 provider 時
judge login <代理人名稱> --provider chatgpt  # 有好幾個時指定是哪一個
```

照畫面打開網址、輸入代碼、登入 ChatGPT，完成後 token 存在代理人資料夾的 `<provider id>.auth.json`
（不要進版控）。之後程式會自己換新 token，不用重複登入；judge 正在跑時重新登入也不用重啟。

這是 OpenAI 給 Codex 用的登入和端點，不是公開的 API，OpenAI 隨時可能改；用的是訂閱方案的額度。
訂閱額度能不能給第三方程式用，請自己確認 OpenAI 的使用條款。

`allowedUserIds` 可以寫成 `"1,2"`、`1` 或 `[1, 2]`。

值的型別不對、或出現不認得的 key（通常是打錯字），啟動時會直接報錯，不會默默略過。

## 本機安裝（Homebrew）

開發期間用一個只在本機的 tap，讓 brew 從這個 repo 編 release 版，
裝好後在任何資料夾都能直接打 `judge run <代理人名稱>`。

這個 tap 跟正式 release 用的 `tom19830924/tap` 無關，不會 push 到任何地方。

### 第一次設定

1. 建本機 tap：

   ```
   brew tap-new tom/local --no-git
   ```

2. 新增 formula，位置在
   `/opt/homebrew/Library/Taps/tom/homebrew-local/Formula/judge.rb`：

   ```ruby
   class Judge < Formula
     desc "Judge agent (Swift, local dev build)"
     homepage "file:///Users/tom/workspace/Judge-Swift"
     head "file:///Users/tom/workspace/Judge-Swift", using: :git, branch: "main"

     depends_on macos: :sequoia

     def install
       system "swift", "build", "--disable-sandbox", "-c", "release", "--product", "judge"
       bin.install ".build/release/judge"
     end
   end
   ```

   - `head` — 原始碼來源：這個 repo 的 `main` 分支
   - `--disable-sandbox` — brew 和 SwiftPM 各有一層 sandbox，兩層會衝突，所以關掉 SwiftPM 的
   - `bin.install` — 把編好的執行檔交給 brew 管理

3. 安裝：

   ```
   brew install --HEAD tom/local/judge
   ```

   brew 會把 `main` clone 到暫存目錄、編譯、把執行檔放進
   `/opt/homebrew/Cellar/judge/HEAD-<commit>/bin/`，
   再連到 `/opt/homebrew/bin/judge`。專案自己的 `.build` 不受影響。

### 更新

brew 只看得到 **已經 commit 到 `main`** 的內容，沒 commit 的改動不會被編進去。

```
brew upgrade --fetch-HEAD judge   # 有新 commit 時，拿最新的重編
brew reinstall judge              # 沒有新 commit 但想強制重編
brew info judge                   # 看目前裝的是哪個 commit（HEAD- 後面那串）
```

換版時是整個換掉檔案，正在執行的舊 judge 不受影響，重啟後才會用到新版。

### 移除

```
brew uninstall judge
brew untap tom/local
```

## 指令

- `/new` — 開新的一段對話，舊的留著
- `/resume` — 列出最近 10 段，按按鈕切過去；也可以打 `/resume 2`
- `/providers` — 列出設定檔裡的服務商（和它們現在用的模型），按按鈕換；也可以打 `/providers 2`。
  下一輪開始生效，`/new` 之後沿用；`/resume` 和重啟後跟著那段對話最後用的服務商。
  清單最下面的「➕ 新增服務商」（或打 `/providers add`）跟 `/init` 一樣問網址、key、模型和推理設定，
  加進設定檔後直接換到那一家
- `/models` — 列出現在這家服務商的模型（即時問它的 `/v1/models`），選一個之後用按鈕問推理設定
  （Claude 問推理開關和力度，GPT、Gemini 只問力度；「預設」是不寫進設定），存進 `config.json`，下一輪開始生效
- `/rename` — 幫目前的對話取名，不帶名稱就由目前的模型取
- `/status` — 目前用哪個模型、在哪一段對話

## 模組

通用元件，跟 Judge 無關，整包搬去別的專案也能用：

- `Foundry` — 錯誤描述、log、文字處理、任意 JSON
- `HTTPKit` — HTTP 請求、重試、JSON 編解碼
- `SQLiteKit` — SQLite 的薄包裝，用系統內建的 libsqlite3

外部服務的 SDK，各自獨立，不知道 Judge 的存在：

- `AnthropicKit` — Anthropic Messages API
- `OpenAIKit` — OpenAI Responses API
- `GeminiKit` — Gemini 原生 API（generateContent）
- `TelegramKit` — Telegram Bot API

Judge 本體：

- `JudgeKit`
  - `Core/` — 與服務商、通訊軟體無關的型別和協定
  - `Adapters/` — 把外部 SDK 接到 Core 的協定上
  - `Runtime/` — 設定、組裝、對話迴圈、對話紀錄
  - `Tools/` — 模型可以呼叫的工具
- `JudgeCLI` — 進入點，產生 `judge` 指令

加一種新的模型 API 格式：寫一個獨立的 SDK，在 `Adapters/` 加轉接器和 `ModelAPI` 定義，再登記到 `Registry`。
只是多一個閘道或模型的話，改設定檔就好，不用改程式。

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
