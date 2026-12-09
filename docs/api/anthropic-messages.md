# Anthropic Messages API（`/v1/messages`）

2026-12-08 經過 mixroute 實測，模型 `claude-opus-5-5`，非串流。範例在 2026-12-09 改成三步迴圈重跑，模型是 Judge 實際在用的 `claude-opus-5`。下面的 JSON 都是實際送出和收到的內容，太長的簽章截短並標上原本的長度。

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

## 範例：三步工具迴圈

題目要模型先查台北、再查高雄（一次查一個），最後做計算。重點是簽章怎麼來回：

1. 第 1 次回覆給了簽章 A
2. 第 2 次請求把 A 原樣送回；第 2 次回覆給了簽章 B
3. 第 3 次請求把 A、B 都原樣送回；第 3 次回覆給了簽章 C，回答完畢

截短的簽章只顯示前 60 字，可以對照前後兩次是不是同一個。

### 第 1 次請求

system 要模型每次呼叫工具前先想一下，所以三次回覆都有推理。

```json
{
  "model": "claude-opus-5",
  "max_tokens": 4096,
  "system": "你是一個簡潔的助理。需要資訊時使用工具，一次只查一個城市。每次呼叫工具之前，先簡短想一下下一步要做什麼。",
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
  },
  "messages": [
    {
      "role": "user",
      "content": [
        {
          "type": "text",
          "text": "先查台北的氣溫，再查高雄的氣溫，然後算出「兩地氣溫差的三次方除以 37 的餘數」，最後用一句話告訴我兩地天氣和答案。"
        }
      ]
    }
  ]
}
```

### 第 1 次回覆

有推理：`thinking` 區塊帶推理摘要和**簽章 A**，後面接一小段文字和工具呼叫。

```json
{
  "model": "claude-opus-5",
  "id": "msg_011ChqSrj3c3W9fe6iuUDjQQ",
  "type": "message",
  "role": "assistant",
  "content": [
    {
      "type": "thinking",
      "thinking": "The user wants both Taipei and Kaohsiung, but I'm limited to one city per query, so I'll check them one after another rather than together. I'll start by looking up Taipei.\n\n",
      "signature": "CAISowYKwwIIFBgCKkAnWWiYVtE71Vnx/WoV7nQUgpjAuH63Q79YblboU/zW…（共 1080 字）"
    },
    {
      "type": "text",
      "text": "我先查台北的天氣。"
    },
    {
      "type": "tool_use",
      "id": "toolu_01Qkh5LZBWdGUksnj3mkXVjF",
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
    "input_tokens": 504,
    "cache_creation_input_tokens": 0,
    "cache_read_input_tokens": 0,
    "cache_creation": {
      "ephemeral_5m_input_tokens": 0,
      "ephemeral_1h_input_tokens": 0
    },
    "output_tokens": 187,
    "output_tokens_details": {
      "thinking_tokens": 127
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

**簽章 A 就在這裡送回去**：assistant 訊息的第 0 塊，跟第 1 次回覆收到的一字不差。

```json
{
  "messages": [
    {
      "role": "user",
      "content": [
        {
          "type": "text",
          "text": "先查台北的氣溫，再查高雄的氣溫，然後算出「兩地氣溫差的三次方除以 37 的餘數」，最後用一句話告訴我兩地天氣和答案。"
        }
      ]
    },
    {
      "role": "assistant",
      "content": [
        {
          "type": "thinking",
          "thinking": "The user wants both Taipei and Kaohsiung, but I'm limited to one city per query, so I'll check them one after another rather than together. I'll start by looking up Taipei.\n\n",
          "signature": "CAISowYKwwIIFBgCKkAnWWiYVtE71Vnx/WoV7nQUgpjAuH63Q79YblboU/zW…（共 1080 字）"
        },
        {
          "type": "text",
          "text": "我先查台北的天氣。"
        },
        {
          "type": "tool_use",
          "id": "toolu_01Qkh5LZBWdGUksnj3mkXVjF",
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
          "tool_use_id": "toolu_01Qkh5LZBWdGUksnj3mkXVjF",
          "content": "{\"city\": \"台北\", \"temp_c\": 18, \"condition\": \"小雨\"}"
        }
      ]
    }
  ]
}
```

### 第 2 次回覆

服務商驗過簽章 A，繼續推理，這次拿到**簽章 B**，再呼叫一次工具。

```json
{
  "model": "claude-opus-5",
  "id": "msg_011ChqSrxSknrUSVWRRGwsLs",
  "type": "message",
  "role": "assistant",
  "content": [
    {
      "type": "thinking",
      "thinking": "Now I'm turning to Kaohsiung.\n\n",
      "signature": "CAIShAQKkwMIFBgCKkBT4rwLlKRNyDcQ2ca83XkFP0rJ5ClOcQt1FBp/iE1Y…（共 700 字）"
    },
    {
      "type": "text",
      "text": "台北拿到了，接著查高雄。"
    },
    {
      "type": "tool_use",
      "id": "toolu_01G7XRoHL8Xe3QVTB38F1U6L",
      "name": "get_weather",
      "input": {
        "city": "高雄"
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
    "input_tokens": 723,
    "cache_creation_input_tokens": 0,
    "cache_read_input_tokens": 0,
    "cache_creation": {
      "ephemeral_5m_input_tokens": 0,
      "ephemeral_1h_input_tokens": 0
    },
    "output_tokens": 77,
    "output_tokens_details": {
      "thinking_tokens": 12
    },
    "service_tier": "standard",
    "inference_geo": "global",
    "speed": "standard"
  },
  "diagnostics": null
}
```

### 第 3 次請求

歷史裡現在有兩則 assistant 訊息，**簽章 A 和簽章 B 都原樣送回**，各自在自己那則的第 0 塊。

```json
{
  "messages": [
    {
      "role": "user",
      "content": [
        {
          "type": "text",
          "text": "先查台北的氣溫，再查高雄的氣溫，然後算出「兩地氣溫差的三次方除以 37 的餘數」，最後用一句話告訴我兩地天氣和答案。"
        }
      ]
    },
    {
      "role": "assistant",
      "content": [
        {
          "type": "thinking",
          "thinking": "The user wants both Taipei and Kaohsiung, but I'm limited to one city per query, so I'll check them one after another rather than together. I'll start by looking up Taipei.\n\n",
          "signature": "CAISowYKwwIIFBgCKkAnWWiYVtE71Vnx/WoV7nQUgpjAuH63Q79YblboU/zW…（共 1080 字）"
        },
        {
          "type": "text",
          "text": "我先查台北的天氣。"
        },
        {
          "type": "tool_use",
          "id": "toolu_01Qkh5LZBWdGUksnj3mkXVjF",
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
          "tool_use_id": "toolu_01Qkh5LZBWdGUksnj3mkXVjF",
          "content": "{\"city\": \"台北\", \"temp_c\": 18, \"condition\": \"小雨\"}"
        }
      ]
    },
    {
      "role": "assistant",
      "content": [
        {
          "type": "thinking",
          "thinking": "Now I'm turning to Kaohsiung.\n\n",
          "signature": "CAIShAQKkwMIFBgCKkBT4rwLlKRNyDcQ2ca83XkFP0rJ5ClOcQt1FBp/iE1Y…（共 700 字）"
        },
        {
          "type": "text",
          "text": "台北拿到了，接著查高雄。"
        },
        {
          "type": "tool_use",
          "id": "toolu_01G7XRoHL8Xe3QVTB38F1U6L",
          "name": "get_weather",
          "input": {
            "city": "高雄"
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
          "tool_use_id": "toolu_01G7XRoHL8Xe3QVTB38F1U6L",
          "content": "{\"city\": \"高雄\", \"temp_c\": 27, \"condition\": \"晴\"}"
        }
      ]
    }
  ]
}
```

### 第 3 次回覆

最後一次推理（**簽章 C**）和回答，`stop_reason` 是 `end_turn`，迴圈結束。簽章 C 要等用戶下一句話進來、對話繼續時才會被送回。

```json
{
  "model": "claude-opus-5",
  "id": "msg_011ChqSs6DaQ3esZSR2ZJvVK",
  "type": "message",
  "role": "assistant",
  "content": [
    {
      "type": "thinking",
      "thinking": "I'm taking the difference 18 minus 27, which gives 9 in absolute value, then cubing it to get 729. Reducing 729 mod 37, 37 times 19 is 703, so the remainder is 26.\n\n",
      "signature": "CAISygQKogMIFBgCKkBy6EALbh++XQayJfc+rxqeKxfeds9LNmnL2qpjj1B/…（共 792 字）"
    },
    {
      "type": "text",
      "text": "台北 18°C 下小雨、高雄 27°C 晴朗，溫差 9°C，9³=729 除以 37 餘 **26**。"
    }
  ],
  "container": null,
  "stop_reason": "end_turn",
  "stop_sequence": null,
  "stop_details": null,
  "usage": {
    "input_tokens": 832,
    "cache_creation_input_tokens": 0,
    "cache_read_input_tokens": 0,
    "cache_creation": {
      "ephemeral_5m_input_tokens": 0,
      "ephemeral_1h_input_tokens": 0
    },
    "output_tokens": 102,
    "output_tokens_details": {
      "thinking_tokens": 50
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
- 簽章原樣送回都會被接受。linkai 不行：它不認自己發出的簽章，見 `linkai-thinking-signature.md`
- 回覆多了 `container`、`stop_details`、`diagnostics` 這幾個欄位，這次都是 `null`
- 其他跟官方的差異見 HANDOFF 的「mixroute 跟官方規格的差異」
