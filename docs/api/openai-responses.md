# OpenAI Responses API（`/v1/responses`）

2026-12-08 經過 mixroute 實測，模型 `gpt-6.1-sol`，非串流。下面的 JSON 都是實際送出和收到的內容，太長的加密內容截短並標上原本的長度。

## 端點

```
POST https://api.mixroute.ai/v1/responses
Authorization: Bearer <key>
Content-Type: application/json
```

## 請求參數

必填：

- `model`：模型名稱
- `input`：對話歷史。可以是一個字串，也可以是項目（item）的陣列，我們用陣列

我們會用到的選填：

- `instructions`：系統提示，字串
- `tools`：工具清單。每個是 `{"type": "function", "name", "description", "parameters"}`，`parameters` 是 JSON Schema。加 `"strict": true` 時，schema 必須列出所有 `required`，並且加上 `"additionalProperties": false`
- `reasoning`：`effort` 是推理強度（`minimal` / `low` / `medium` / `high` 等），`summary` 設 `auto` 或 `detailed` 才會回推理摘要
- `include: ["reasoning.encrypted_content"]`：要回加密推理，下次才能送回去
- `store: false`：不讓 OpenAI 存對話。我們每次自己送完整歷史，所以設成 `false`。設 `true` 可以改用 `previous_response_id` 接續，但那樣歷史在 OpenAI 那邊，換模型就接不回來
- `max_output_tokens`：最多產生多少 token，推理也算在內

## 範例：兩步工具迴圈

題目要模型先查天氣、再做計算。第 1 次請求模型決定呼叫工具，第 2 次帶上工具結果，模型推理後回答。

### 第 1 次請求

```json
{
  "model": "gpt-6.1-sol",
  "instructions": "你是一個簡潔的助理。需要資訊時使用工具。",
  "input": [
    {
      "role": "user",
      "content": [
        {
          "type": "input_text",
          "text": "查台北現在的氣溫，然後算出「氣溫的三次方除以 37 的餘數」，最後用一句話告訴我天氣和答案。"
        }
      ]
    }
  ],
  "tools": [
    {
      "type": "function",
      "name": "get_weather",
      "description": "查詢城市目前的天氣",
      "parameters": {
        "type": "object",
        "properties": {
          "city": {
            "type": "string",
            "description": "城市名稱"
          }
        },
        "required": [
          "city"
        ],
        "additionalProperties": false
      },
      "strict": true
    }
  ],
  "reasoning": {
    "effort": "high",
    "summary": "auto"
  },
  "include": [
    "reasoning.encrypted_content"
  ],
  "store": false,
  "max_output_tokens": 4096
}
```

### 第 1 次回覆

模型沒有推理（`reasoning_tokens` 是 0），直接呼叫工具。回覆有很多欄位只是把請求參數回傳一次，這裡省略，只留我們會用到的。

```json
{
  "id": "resp_00b8de48c31b73ca016b17b535aaf487d18e675e8344264243",
  "object": "response",
  "status": "completed",
  "model": "gpt-6.1-sol",
  "output": [
    {
      "id": "fc_00b8de48c31b73ca016b17b537233487d1bb46f9d7810be650",
      "type": "function_call",
      "status": "completed",
      "arguments": "{\"city\":\"台北\"}",
      "call_id": "call_zrnYstCFjImMfbgMCuMf7g56",
      "name": "get_weather"
    }
  ],
  "incomplete_details": null,
  "usage": {
    "input_tokens": 111,
    "input_tokens_details": {
      "cache_write_tokens": 0,
      "cached_tokens": 0
    },
    "output_tokens": 19,
    "output_tokens_details": {
      "reasoning_tokens": 0
    },
    "total_tokens": 130
  }
}
```

### 第 2 次請求

其他參數跟第 1 次一樣，只有 `input` 多了兩個項目：上一次回覆的 `output` 原樣接上，再加一個 `function_call_output` 放工具結果。

```json
{
  "input": [
    {
      "role": "user",
      "content": [
        {
          "type": "input_text",
          "text": "查台北現在的氣溫，然後算出「氣溫的三次方除以 37 的餘數」，最後用一句話告訴我天氣和答案。"
        }
      ]
    },
    {
      "id": "fc_00b8de48c31b73ca016b17b537233487d1bb46f9d7810be650",
      "type": "function_call",
      "status": "completed",
      "arguments": "{\"city\":\"台北\"}",
      "call_id": "call_zrnYstCFjImMfbgMCuMf7g56",
      "name": "get_weather"
    },
    {
      "type": "function_call_output",
      "call_id": "call_zrnYstCFjImMfbgMCuMf7g56",
      "output": "{\"city\": \"台北\", \"temp_c\": 18, \"condition\": \"小雨\"}"
    }
  ]
}
```

### 第 2 次回覆

這次有推理：先是一個 `reasoning` 項目（摘要加上加密的推理），再來是最後的回答。

```json
{
  "id": "resp_00b8de48c31b73ca016b17b537a5e887d1a5ca50fbc6d777be",
  "object": "response",
  "status": "completed",
  "model": "gpt-6.1-sol",
  "output": [
    {
      "id": "rs_00b8de48c31b73ca016b17b5399e7087d1b4907119b15e5bb8",
      "type": "reasoning",
      "content": [],
      "encrypted_content": "gAAAAABrF7U8BxOOSwpsiU5PlYiTWF9-nw7Favq8ckRBE3FcAbAWSxeOFn68…（共 2020 字）",
      "summary": [
        {
          "type": "summary_text",
          "text": "**Calculating and summarizing**\n\nI need to do some math here…（共 292 字）"
        }
      ]
    },
    {
      "id": "msg_00b8de48c31b73ca016b17b53be56887d1b7e470c2e40ca928",
      "type": "message",
      "status": "completed",
      "content": [
        {
          "type": "output_text",
          "annotations": [],
          "logprobs": [],
          "text": "台北現在小雨、氣溫 18°C，氣溫的三次方除以 37 的餘數是 23。"
        }
      ],
      "phase": "final_answer",
      "role": "assistant"
    }
  ],
  "incomplete_details": null,
  "usage": {
    "input_tokens": 162,
    "input_tokens_details": {
      "cache_write_tokens": 0,
      "cached_tokens": 0
    },
    "output_tokens": 99,
    "output_tokens_details": {
      "reasoning_tokens": 61
    },
    "total_tokens": 261
  }
}
```

## 回覆欄位

**`output`**：一個陣列，每個元素是一個項目（item），依 `type` 分：

- `reasoning`：推理。`id` 是 `rs_` 開頭；`summary` 是摘要陣列（`summary_text`）；`encrypted_content` 是加密的推理內容，要請求時有 `include` 才會回；`content` 是空陣列
- `message`：文字回覆。`id` 是 `msg_` 開頭；文字在 `content[].text`（`type` 是 `output_text`）；`phase` 是 `final_answer` 表示最後的回答
- `function_call`：工具呼叫。**有兩個 id**：`id`（`fc_` 開頭）是這個項目的 id，`call_id`（`call_` 開頭）用來對應工具結果。`arguments` 是 **JSON 字串**，要自己解析，這點跟 Anthropic、Gemini 給物件不一樣

**沒有 `stop_reason`**，要自己判斷：

- `output` 裡有 `function_call`：要呼叫工具
- `status` 是 `completed`，沒有 `function_call`：正常講完
- `status` 是 `incomplete`：被截斷，原因在 `incomplete_details.reason`（例如 `max_output_tokens`）

**`usage`**：

- `input_tokens`：送進去的 token，**含**快取命中的部分；命中的另外列在 `input_tokens_details.cached_tokens`
- `output_tokens`：產生的 token，含推理；推理部分另外列在 `output_tokens_details.reasoning_tokens`

## 歷史怎麼帶回去

- 上一次回覆的 `output` 項目**原樣**接到 `input` 後面：`reasoning`（含 `encrypted_content`）、`function_call`、`message` 都是
- 工具結果是一個獨立項目：`{"type": "function_call_output", "call_id": …, "output": "…"}`，`call_id` 對應 `function_call.call_id`（不是 `fc_` 那個 `id`），`output` 是字串
- `reasoning` 項目的加密內容只有同一個模型讀得懂，送給別的模型會回 400（Hermes 原始碼註解這樣寫，我們沒有實測）
- 沒有 user / assistant 交替的限制，項目依時間順序排就好

## 實測觀察（mixroute）

- 回覆多了 `content_filters`（Azure 的內容過濾結果）
- 請求的 `reasoning.summary` 是 `auto`，回覆裡顯示成 `detailed`
- 回覆被截斷時 `usage.output_tokens` 是 0（HANDOFF 記錄的現象）
- `gpt-6.1-sol` 經過 mixroute 回的 owned_by 是 azure，背後是 Azure OpenAI
