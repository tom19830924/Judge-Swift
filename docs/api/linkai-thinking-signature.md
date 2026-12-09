# linkai：送回推理簽章被拒絕（實測紀錄）

2026-12-09 實測，`https://linkai.llc/v1/messages`，模型 `claude-opus-5`，非串流。
請求內容跟 `anthropic-messages.md` 的「三步工具迴圈」完全一樣（同一支腳本，只換網址和 key）。
下面的 JSON 都是實際送出和收到的內容，太長的簽章截短並標上原本的長度。

## 結論

linkai 第 1 次回覆給了推理和簽章；第 2 次請求把它**原封不動**送回去，linkai 回 400：
`messages.1.content.0: Invalid signature in thinking block`。
`messages.1.content.0` 就是第 2 次請求裡 assistant 訊息的第 0 塊，也就是 linkai 自己剛發出的 `thinking` 區塊。
迴圈走不到第 3 次。

同一天另外跑了 8 輪「拿簽章、送回 3 次」：linkai 24 次送回全部 400，mixroute 24 次全部成功。

**把推理關掉就正常**：`thinking` 改成 `{"type": "disabled"}`、其他都不變，同樣的三步迴圈跑 3 次全部成功，
答案也都對（餘數 26）。回覆裡沒有 `thinking` 區塊（`thinking_tokens` 是 0），沒有簽章要送回，自然就不會出錯。
Judge 的設定檔把 linkai 模型的 `thinking` 寫成 `false`，送出的就是這個值。

## 跟 mixroute 不一樣的地方

- id 是 `msg_bdrk_`、`toolu_bdrk_` 後面接一串小寫亂碼；mixroute 是官方格式 `msg_01…`、`toolu_01…`
- `tool_use` 沒有 `caller` 欄位；`usage` 沒有 `inference_geo`、`speed`；沒有 `diagnostics`
- 錯誤是 Bedrock 的 `InvokeModel` 回的，`error.type` 是 `<nil>`

### 第 1 次請求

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

### 第 1 次回覆（HTTP 200）

```json
{
  "id": "msg_bdrk_rr7tictwzkg4nza6cbfhkxmd6snp6enxnr5mnalsmoijzlpi7uga",
  "type": "message",
  "role": "assistant",
  "model": "claude-opus-5",
  "content": [
    {
      "type": "thinking",
      "thinking": "I'm working through Taipei first and then Kaohsiung, taking the cities one at a time.",
      "signature": "CAISngIKhwEIEBgCKkDhu/7AFb5nBsv03sJp+ZYtQ5kykL1/ePMkjQw/Nnnr…（共 708 字）"
    },
    {
      "type": "text",
      "text": "我先查台北的氣溫。"
    },
    {
      "type": "tool_use",
      "id": "toolu_bdrk_55u5rgdedmkcuevqluxopr5xy27s6oc2iyww5fbnwsm4pxcpo6oq",
      "name": "get_weather",
      "input": {
        "city": "台北"
      }
    }
  ],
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
    "output_tokens": 107,
    "output_tokens_details": {
      "thinking_tokens": 42
    },
    "service_tier": "standard"
  },
  "container": null
}
```

### 第 2 次請求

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
          "thinking": "I'm working through Taipei first and then Kaohsiung, taking the cities one at a time.",
          "signature": "CAISngIKhwEIEBgCKkDhu/7AFb5nBsv03sJp+ZYtQ5kykL1/ePMkjQw/Nnnr…（共 708 字）"
        },
        {
          "type": "text",
          "text": "我先查台北的氣溫。"
        },
        {
          "type": "tool_use",
          "id": "toolu_bdrk_55u5rgdedmkcuevqluxopr5xy27s6oc2iyww5fbnwsm4pxcpo6oq",
          "name": "get_weather",
          "input": {
            "city": "台北"
          }
        }
      ]
    },
    {
      "role": "user",
      "content": [
        {
          "type": "tool_result",
          "tool_use_id": "toolu_bdrk_55u5rgdedmkcuevqluxopr5xy27s6oc2iyww5fbnwsm4pxcpo6oq",
          "content": "{\"city\": \"台北\", \"temp_c\": 18, \"condition\": \"小雨\"}"
        }
      ]
    }
  ]
}
```

### 第 2 次回覆（HTTP 400）

```json
{
  "error": {
    "type": "<nil>",
    "message": "InvokeModel: operation error Bedrock Runtime: InvokeModel, https response error StatusCode: 400, RequestID: b782e3c2-7d39-46ab-9c3d-617776ddde79, ValidationException: messages.1.content.0: Invalid `signature` in `thinking` block (request id: 202612090331551975609028268d9d6ZS3XMIoq)"
  },
  "type": "error"
}
```

