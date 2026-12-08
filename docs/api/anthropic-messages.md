# Anthropic Messages API（`/v1/messages`）

2026-12-08 經過 mixroute 實測，模型 `claude-opus-5-5`，非串流。下面的 JSON 都是實際送出和收到的內容，太長的簽章截短並標上原本的長度。

## 端點

```
POST https://api.mixroute.ai/v1/messages
x-api-key: <key>
anthropic-version: 2023-06-01
Content-Type: application/json
```

## 請求參數

必填：

- `model`：模型名稱
- `max_tokens`：這次回覆最多產生多少 token，推理也算在內
- `messages`：對話歷史，user / assistant 交替

我們會用到的選填：

- `system`：系統提示，字串。不放在 `messages` 裡。
- `tools`：工具清單，每個有 `name`、`description`、`input_schema`（JSON Schema）
- `thinking`：推理設定。新模型用 `{"type": "adaptive", "display": "summarized"}`，由模型自己決定要不要推理；`display` 是 `summarized` 才看得到推理摘要。舊寫法 `{"type": "enabled", "budget_tokens": N}` 在新模型上會回 400。Opus 5.5 不能關推理。
- `output_config.effort`：`low` / `medium` / `high` / `xhigh` / `max`，影響推理深度、工具呼叫次數和回答長度

## 範例：兩步工具迴圈

題目要模型先查天氣、再做計算。第 1 次請求模型決定呼叫工具，第 2 次帶上工具結果，模型推理後回答。

### 第 1 次請求

```json
{
  "model": "claude-opus-5-5",
  "max_tokens": 4096,
  "system": "你是一個簡潔的助理。需要資訊時使用工具。",
  "messages": [
    {
      "role": "user",
      "content": [
        {
          "type": "text",
          "text": "查台北現在的氣溫，然後算出「氣溫的三次方除以 37 的餘數」，最後用一句話告訴我天氣和答案。"
        }
      ]
    }
  ],
  "tools": [
    {
      "name": "get_weather",
      "description": "查詢城市目前的天氣",
      "input_schema": {
        "type": "object",
        "properties": {
          "city": {
            "type": "string",
            "description": "城市名稱"
          }
        },
        "required": [
          "city"
        ]
      }
    }
  ],
  "thinking": {
    "type": "adaptive",
    "display": "summarized"
  },
  "output_config": {
    "effort": "high"
  }
}
```

### 第 1 次回覆

模型沒有推理，直接呼叫工具（`thinking_tokens` 是 0）。adaptive 模式下推理是模型自己決定的。

```json
{
  "model": "claude-opus-5-5",
  "id": "msg_011ChotFdvKtXFeS6sopMFZv",
  "type": "message",
  "role": "assistant",
  "content": [
    {
      "type": "tool_use",
      "id": "toolu_01KiGFi9H2rUACz8GCeJ2Qav",
      "name": "get_weather",
      "input": {
        "city": "台北"
      },
      "caller": {
        "type": "direct"
      }
    }
  ],
  "container": null,
  "stop_reason": "tool_use",
  "stop_sequence": null,
  "stop_details": null,
  "usage": {
    "input_tokens": 453,
    "cache_creation_input_tokens": 0,
    "cache_read_input_tokens": 0,
    "cache_creation": {
      "ephemeral_5m_input_tokens": 0,
      "ephemeral_1h_input_tokens": 0
    },
    "output_tokens": 49,
    "output_tokens_details": {
      "thinking_tokens": 0
    },
    "service_tier": "standard",
    "inference_geo": "global",
    "speed": "standard"
  },
  "diagnostics": null
}
```

### 第 2 次請求

其他參數跟第 1 次一樣，只有 `messages` 多了兩則：上一次的回覆原樣當成 assistant 訊息，再加一則 user 訊息放工具結果。

```json
{
  "messages": [
    {
      "role": "user",
      "content": [
        {
          "type": "text",
          "text": "查台北現在的氣溫，然後算出「氣溫的三次方除以 37 的餘數」，最後用一句話告訴我天氣和答案。"
        }
      ]
    },
    {
      "role": "assistant",
      "content": [
        {
          "type": "tool_use",
          "id": "toolu_01KiGFi9H2rUACz8GCeJ2Qav",
          "name": "get_weather",
          "input": {
            "city": "台北"
          },
          "caller": {
            "type": "direct"
          }
        }
      ]
    },
    {
      "role": "user",
      "content": [
        {
          "type": "tool_result",
          "tool_use_id": "toolu_01KiGFi9H2rUACz8GCeJ2Qav",
          "content": "{\"city\": \"台北\", \"temp_c\": 18, \"condition\": \"小雨\"}"
        }
      ]
    }
  ]
}
```

### 第 2 次回覆

這次有推理：`thinking` 區塊帶推理摘要和簽章，後面接最後的回答。

```json
{
  "model": "claude-opus-5-5",
  "id": "msg_011ChotFiGWxv1G4KcNHr9oZ",
  "type": "message",
  "role": "assistant",
  "content": [
    {
      "type": "thinking",
      "thinking": "I'm computing 18 cubed, which is 5832, and then reducing it mod 37. Since 37 times 157 is 5809, the remainder is 23.\n\n",
      "signature": "CAQS5wQKEAgUGAI4AUIIdGhpbmtpbmcSDJI346eYOHxiz6cCghoM5RXZd3bZ…（共 832 字）"
    },
    {
      "type": "text",
      "text": "台北現在下小雨，氣溫 18°C，18³ = 5832，除以 37 的餘數是 **23**。"
    }
  ],
  "container": null,
  "stop_reason": "end_turn",
  "stop_sequence": null,
  "stop_details": null,
  "usage": {
    "input_tokens": 534,
    "cache_creation_input_tokens": 0,
    "cache_read_input_tokens": 0,
    "cache_creation": {
      "ephemeral_5m_input_tokens": 0,
      "ephemeral_1h_input_tokens": 0
    },
    "output_tokens": 82,
    "output_tokens_details": {
      "thinking_tokens": 39
    },
    "service_tier": "standard",
    "inference_geo": "global",
    "speed": "standard"
  },
  "diagnostics": null
}
```

## 回覆欄位

**`content`**：一個陣列，每個元素是一個區塊，依 `type` 分：

- `text`：文字，`text` 欄位
- `thinking`：推理。`thinking` 是摘要文字（`display` 不是 `summarized` 時是空字串），`signature` 是簽章
- `redacted_thinking`：被安全系統遮掉的推理，只有一個加密的 `data` 欄位，要原樣送回
- `tool_use`：工具呼叫。`id`（`toolu_` 開頭）、`name`、`input`（**物件**，不是字串）。實測還多了一個 `caller` 欄位

**`stop_reason`**：為什麼停下來

- `end_turn`：正常講完
- `tool_use`：要呼叫工具，等工具結果
- `max_tokens`：碰到 `max_tokens` 上限被截斷
- 其他：`stop_sequence`、`pause_turn`、`refusal`、`model_context_window_exceeded`

**`usage`**：

- `input_tokens`：這次送進去的 token。**不含**快取的部分，快取另外算在 `cache_creation_input_tokens`（寫入快取）和 `cache_read_input_tokens`（命中快取）
- `output_tokens`：產生的 token，含推理。推理部分另外列在 `output_tokens_details.thinking_tokens`

## 歷史怎麼帶回去

- 上一次回覆的 `content` **整個原樣**當成一則 `assistant` 訊息
- 工具結果放在下一則 `user` 訊息裡，每個結果一個 `tool_result` 區塊：`tool_use_id` 對應 `tool_use.id`，`content` 是結果（字串或區塊陣列），失敗時加 `"is_error": true`
- 一次呼叫多個工具時，所有結果放在**同一則** user 訊息裡
- `thinking` 和 `redacted_thinking` 要**一字不改**送回，改了會被拒絕。官方建議同一輪工具迴圈裡的推理要送回；Judge-Swift 之前實測過不送也不會報錯（見 `Model.swift` 裡 `Reasoning` 的註解）
- user / assistant 一定要交替，不能連續兩則同角色

## 實測觀察（mixroute）

- `tool_use` 多了 `caller: {"type": "direct"}`，原樣送回沒有問題
- 回覆多了 `container`、`stop_details`、`diagnostics` 這幾個欄位，這次都是 `null`
- 其他跟官方的差異見 HANDOFF 的「mixroute 跟官方規格的差異」
