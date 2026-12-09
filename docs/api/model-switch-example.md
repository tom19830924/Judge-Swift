# 換模型前後的請求和回覆（實測紀錄）

2026-12-09 實測，全部走 mixroute。第 1 輪用 `claude-opus-5`（Anthropic Messages），打 `/model 2` 換成
`gpt-6.1-sol`（OpenAI Responses）再問第 2 輪，每輪兩步：先呼叫工具查天氣，再回答。

內容是用 `Tests/JudgeKitTests/LiveSwitchRecordTest.swift` 錄的：走 Judge 實際的 Agent 和轉接器，只在 HTTP
那一層多記一份，所以下面就是程式真正送出和收到的 JSON。key 遮成 `<key>`，太長的簽章和加密內容截短並標上原本的長度。

```
JUDGE_LIVE=1 swift test --filter LiveSwitchRecordTest
```

## 重點

- **同一家、同一個模型**：assistant 訊息用原文原樣送回，推理和簽章都在（第 1 輪第 2 次請求）。
- **換了模型**：別家留下的 assistant 訊息用通用格式轉成這家的寫法，推理整個拿掉（第 2 輪第 1 次請求）。
- **兩種會混在一起**：換模型後，GPT 自己的回覆用原文，Claude 留下的用通用格式（第 2 輪第 2 次請求）。
- system prompt、工具清單、對話內容都一樣，只是每家的欄位和寫法不同。轉換規則見 `docs/schema.md` 的「組請求的規則」。

用到的工具 `get_weather` 回固定的資料：台北 18°C 小雨、高雄 27°C 晴。

## 第 1 輪・第 1 次請求（Claude）

對話裡只有你的第一句話。`system` 是 system prompt，`thinking` 和 `output_config` 是推理設定，`cache_control` 是 Judge 自動加的 prompt cache 標記。

```
POST https://api.mixroute.ai/v1/messages
anthropic-version: 2023-06-01
content-type: application/json
x-api-key: <key>
```

```json
{
  "max_tokens": 16000,
  "messages": [
    {
      "content": [
        {
          "cache_control": {
            "type": "ephemeral"
          },
          "text": "查台北現在的天氣。",
          "type": "text"
        }
      ],
      "role": "user"
    }
  ],
  "model": "claude-opus-5",
  "output_config": {
    "effort": "high"
  },
  "system": [
    {
      "cache_control": {
        "type": "ephemeral"
      },
      "text": "你是一個簡潔的助理。需要資訊時使用工具，一次只查一個城市。每次呼叫工具之前，先簡短想一下下一步要做什麼。",
      "type": "text"
    }
  ],
  "thinking": {
    "display": "summarized",
    "type": "adaptive"
  },
  "tools": [
    {
      "description": "查詢城市目前的天氣",
      "input_schema": {
        "properties": {
          "city": {
            "description": "城市名稱",
            "type": "string"
          }
        },
        "required": [
          "city"
        ],
        "type": "object"
      },
      "name": "get_weather"
    }
  ]
}
```

### 回覆（HTTP 200）

有推理（`thinking` 區塊加簽章），接著一句話和工具呼叫。

```json
{
  "model": "claude-opus-5",
  "id": "msg_011Chqjciiqv3KYtUPuwX2ua",
  "type": "message",
  "role": "assistant",
  "content": [
    {
      "type": "thinking",
      "thinking": "I need the Taipei weather, so I'll call the tool once and keep my explanation short before making the call.\n\n",
      "signature": "CAIS8wMKwwIIFBgCKkDaZzpwLFw7WWXEa+D7l5fVxrjX49X1RjjAyDffn5a4…（共 676 字）"
    },
    {
      "type": "text",
      "text": "我先查台北的目前天氣。"
    },
    {
      "type": "tool_use",
      "id": "toolu_01NPJfaddDhwmH3V2MBufggq",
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
    "input_tokens": 445,
    "cache_creation_input_tokens": 0,
    "cache_read_input_tokens": 0,
    "cache_creation": {
      "ephemeral_5m_input_tokens": 0,
      "ephemeral_1h_input_tokens": 0
    },
    "output_tokens": 91,
    "output_tokens_details": {
      "thinking_tokens": 29
    },
    "service_tier": "standard",
    "inference_geo": "global",
    "speed": "standard"
  },
  "diagnostics": null
}
```

## 第 1 輪・第 2 次請求（Claude）

上一次的回覆**原封不動**當成 assistant 訊息，推理和簽章都在裡面（同一家、同一個模型，所以用原文送回）；後面接一則 user 訊息放工具結果。

```
POST https://api.mixroute.ai/v1/messages
anthropic-version: 2023-06-01
content-type: application/json
x-api-key: <key>
```

```json
{
  "max_tokens": 16000,
  "messages": [
    {
      "content": [
        {
          "cache_control": {
            "type": "ephemeral"
          },
          "text": "查台北現在的天氣。",
          "type": "text"
        }
      ],
      "role": "user"
    },
    {
      "content": [
        {
          "signature": "CAIS8wMKwwIIFBgCKkDaZzpwLFw7WWXEa+D7l5fVxrjX49X1RjjAyDffn5a4…（共 676 字）",
          "thinking": "I need the Taipei weather, so I'll call the tool once and keep my explanation short before making the call.\n\n",
          "type": "thinking"
        },
        {
          "text": "我先查台北的目前天氣。",
          "type": "text"
        },
        {
          "id": "toolu_01NPJfaddDhwmH3V2MBufggq",
          "input": {
            "city": "台北"
          },
          "name": "get_weather",
          "type": "tool_use"
        }
      ],
      "role": "assistant"
    },
    {
      "content": [
        {
          "cache_control": {
            "type": "ephemeral"
          },
          "content": "{\"city\": \"台北\", \"temp_c\": 18, \"condition\": \"小雨\"}",
          "is_error": false,
          "tool_use_id": "toolu_01NPJfaddDhwmH3V2MBufggq",
          "type": "tool_result"
        }
      ],
      "role": "user"
    }
  ],
  "model": "claude-opus-5",
  "output_config": {
    "effort": "high"
  },
  "system": [
    {
      "cache_control": {
        "type": "ephemeral"
      },
      "text": "你是一個簡潔的助理。需要資訊時使用工具，一次只查一個城市。每次呼叫工具之前，先簡短想一下下一步要做什麼。",
      "type": "text"
    }
  ],
  "thinking": {
    "display": "summarized",
    "type": "adaptive"
  },
  "tools": [
    {
      "description": "查詢城市目前的天氣",
      "input_schema": {
        "properties": {
          "city": {
            "description": "城市名稱",
            "type": "string"
          }
        },
        "required": [
          "city"
        ],
        "type": "object"
      },
      "name": "get_weather"
    }
  ]
}
```

### 回覆（HTTP 200）

拿到工具結果，直接回答，這一輪結束。

```json
{
  "model": "claude-opus-5",
  "id": "msg_011ChqjcrLEqGnDEEFAy27xW",
  "type": "message",
  "role": "assistant",
  "content": [
    {
      "type": "text",
      "text": "台北現在 18°C，下小雨，出門記得帶把傘。"
    }
  ],
  "container": null,
  "stop_reason": "end_turn",
  "stop_sequence": null,
  "stop_details": null,
  "usage": {
    "input_tokens": 2,
    "cache_creation_input_tokens": 566,
    "cache_read_input_tokens": 0,
    "cache_creation": {
      "ephemeral_5m_input_tokens": 566,
      "ephemeral_1h_input_tokens": 0
    },
    "output_tokens": 26,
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

---

用戶打 `/model 2`，換成 mixroute 的 GPT。這一步不送任何請求，只改這個聊天室接下來用的模型。

---

## 第 2 輪・第 1 次請求（換成 GPT）

換模型後的第一個請求。重點看 `input`：

- 整段歷史都是 Claude 留下的，轉成 OpenAI 的格式：文字變成 `output_text`，`tool_use` 變成 `function_call`（`arguments` 從物件變成 JSON 字串，`call_id` 沿用 Claude 的 `toolu_…`），工具結果變成獨立一項 `function_call_output`
- Claude 的 `thinking` 和簽章**整個不見了**：別家的推理不送
- system prompt 放在 `instructions`；工具的寫法也換成 OpenAI 的（`parameters` 取代 `input_schema`）
- 網址換成 `/v1/responses`，key 改放在 `authorization` 標頭

```
POST https://api.mixroute.ai/v1/responses
authorization: <key>
content-type: application/json
```

```json
{
  "include": [
    "reasoning.encrypted_content"
  ],
  "input": [
    {
      "content": [
        {
          "text": "查台北現在的天氣。",
          "type": "input_text"
        }
      ],
      "role": "user"
    },
    {
      "content": [
        {
          "text": "我先查台北的目前天氣。",
          "type": "output_text"
        }
      ],
      "role": "assistant"
    },
    {
      "arguments": "{\"city\":\"台北\"}",
      "call_id": "toolu_01NPJfaddDhwmH3V2MBufggq",
      "name": "get_weather",
      "type": "function_call"
    },
    {
      "call_id": "toolu_01NPJfaddDhwmH3V2MBufggq",
      "output": "{\"city\": \"台北\", \"temp_c\": 18, \"condition\": \"小雨\"}",
      "type": "function_call_output"
    },
    {
      "content": [
        {
          "text": "台北現在 18°C，下小雨，出門記得帶把傘。",
          "type": "output_text"
        }
      ],
      "role": "assistant"
    },
    {
      "content": [
        {
          "text": "再查高雄的天氣，跟台北比一比哪裡比較熱。",
          "type": "input_text"
        }
      ],
      "role": "user"
    }
  ],
  "instructions": "你是一個簡潔的助理。需要資訊時使用工具，一次只查一個城市。每次呼叫工具之前，先簡短想一下下一步要做什麼。",
  "max_output_tokens": 16000,
  "model": "gpt-6.1-sol",
  "reasoning": {
    "effort": "high",
    "summary": "auto"
  },
  "store": false,
  "tools": [
    {
      "description": "查詢城市目前的天氣",
      "name": "get_weather",
      "parameters": {
        "properties": {
          "city": {
            "description": "城市名稱",
            "type": "string"
          }
        },
        "required": [
          "city"
        ],
        "type": "object"
      },
      "type": "function"
    }
  ]
}
```

### 回覆（HTTP 200）

GPT 這次沒有推理（`reasoning_tokens` 是 0），所以沒有 `reasoning` 項目；一句話加上工具呼叫。

```json
{
  "id": "resp_00b4f279c9f0e220016b18ff31c84487d1bbc1b9889571fd01",
  "object": "response",
  "created_at": 1796800305,
  "status": "completed",
  "access_programs": null,
  "background": false,
  "completed_at": 1796800308,
  "content_filters": [
    {
      "blocked": false,
      "source_type": "prompt",
      "content_filter_raw": [],
      "content_filter_results": {},
      "content_filter_offsets": {
        "start_offset": 0,
        "end_offset": 294,
        "check_offset": 0
      }
    },
    {
      "blocked": false,
      "source_type": "completion",
      "content_filter_raw": [],
      "content_filter_results": {},
      "content_filter_offsets": {
        "start_offset": 0,
        "end_offset": 40,
        "check_offset": 0
      }
    }
  ],
  "error": null,
  "frequency_penalty": 0.0,
  "incomplete_details": null,
  "instructions": "你是一個簡潔的助理。需要資訊時使用工具，一次只查一個城市。每次呼叫工具之前，先簡短想一下下一步要做什麼。",
  "max_output_tokens": 16000,
  "max_tool_calls": null,
  "model": "gpt-6.1-sol",
  "moderation": null,
  "output": [
    {
      "id": "msg_00b4f279c9f0e220016b18ff33823c87d1ae08787e763f8235",
      "type": "message",
      "status": "completed",
      "content": [
        {
          "type": "output_text",
          "annotations": [],
          "logprobs": [],
          "text": "我先查高雄目前的天氣，再和剛才台北的 18°C 比較。"
        }
      ],
      "phase": "commentary",
      "role": "assistant"
    },
    {
      "id": "fc_00b4f279c9f0e220016b18ff33f80087d1a275655056170fb5",
      "type": "function_call",
      "status": "completed",
      "arguments": "{\"city\":\"高雄\"}",
      "call_id": "call_vrKNlmo106My3VsjMlsFkJlN",
      "name": "get_weather"
    }
  ],
  "parallel_tool_calls": true,
  "presence_penalty": 0.0,
  "previous_response_id": null,
  "prompt_cache_key": null,
  "prompt_cache_retention": "24h",
  "reasoning": {
    "context": "all_turns",
    "effort": "high",
    "mode": "standard",
    "summary": "detailed"
  },
  "safety_identifier": null,
  "service_tier": "default",
  "store": false,
  "temperature": 1.0,
  "text": {
    "format": {
      "type": "text"
    },
    "verbosity": "medium"
  },
  "tool_choice": "auto",
  "tool_usage": {
    "image_gen": {
      "input_tokens": 0,
      "input_tokens_details": {
        "image_tokens": 0,
        "text_tokens": 0
      },
      "output_tokens": 0,
      "output_tokens_details": {
        "image_tokens": 0,
        "text_tokens": 0
      },
      "total_tokens": 0
    },
    "web_search": {
      "num_requests": 0
    }
  },
  "tools": [
    {
      "type": "function",
      "description": "查詢城市目前的天氣",
      "name": "get_weather",
      "output_schema": null,
      "parameters": {
        "properties": {
          "city": {
            "description": "城市名稱",
            "type": "string"
          }
        },
        "required": [
          "city"
        ],
        "type": "object",
        "additionalProperties": false
      },
      "strict": true
    }
  ],
  "top_logprobs": 0,
  "top_p": 0.98,
  "truncation": "disabled",
  "usage": {
    "input_tokens": 219,
    "input_tokens_details": {
      "cache_write_tokens": 0,
      "cached_tokens": 0
    },
    "output_tokens": 49,
    "output_tokens_details": {
      "reasoning_tokens": 0
    },
    "total_tokens": 268
  },
  "user": null,
  "metadata": {}
}
```

## 第 2 輪・第 2 次請求（GPT）

同一個請求裡兩種寫法混在一起：前面 Claude 留下的部分一樣用通用格式轉；GPT 自己上一步的回覆則用原文送回，所以多了 `phase`、`status`、`annotations` 這些只有原文才有的欄位。

```
POST https://api.mixroute.ai/v1/responses
authorization: <key>
content-type: application/json
```

```json
{
  "include": [
    "reasoning.encrypted_content"
  ],
  "input": [
    {
      "content": [
        {
          "text": "查台北現在的天氣。",
          "type": "input_text"
        }
      ],
      "role": "user"
    },
    {
      "content": [
        {
          "text": "我先查台北的目前天氣。",
          "type": "output_text"
        }
      ],
      "role": "assistant"
    },
    {
      "arguments": "{\"city\":\"台北\"}",
      "call_id": "toolu_01NPJfaddDhwmH3V2MBufggq",
      "name": "get_weather",
      "type": "function_call"
    },
    {
      "call_id": "toolu_01NPJfaddDhwmH3V2MBufggq",
      "output": "{\"city\": \"台北\", \"temp_c\": 18, \"condition\": \"小雨\"}",
      "type": "function_call_output"
    },
    {
      "content": [
        {
          "text": "台北現在 18°C，下小雨，出門記得帶把傘。",
          "type": "output_text"
        }
      ],
      "role": "assistant"
    },
    {
      "content": [
        {
          "text": "再查高雄的天氣，跟台北比一比哪裡比較熱。",
          "type": "input_text"
        }
      ],
      "role": "user"
    },
    {
      "content": [
        {
          "annotations": [],
          "logprobs": [],
          "text": "我先查高雄目前的天氣，再和剛才台北的 18°C 比較。",
          "type": "output_text"
        }
      ],
      "phase": "commentary",
      "role": "assistant",
      "status": "completed",
      "type": "message"
    },
    {
      "arguments": "{\"city\":\"高雄\"}",
      "call_id": "call_vrKNlmo106My3VsjMlsFkJlN",
      "name": "get_weather",
      "status": "completed",
      "type": "function_call"
    },
    {
      "call_id": "call_vrKNlmo106My3VsjMlsFkJlN",
      "output": "{\"city\": \"高雄\", \"temp_c\": 27, \"condition\": \"晴\"}",
      "type": "function_call_output"
    }
  ],
  "instructions": "你是一個簡潔的助理。需要資訊時使用工具，一次只查一個城市。每次呼叫工具之前，先簡短想一下下一步要做什麼。",
  "max_output_tokens": 16000,
  "model": "gpt-6.1-sol",
  "reasoning": {
    "effort": "high",
    "summary": "auto"
  },
  "store": false,
  "tools": [
    {
      "description": "查詢城市目前的天氣",
      "name": "get_weather",
      "parameters": {
        "properties": {
          "city": {
            "description": "城市名稱",
            "type": "string"
          }
        },
        "required": [
          "city"
        ],
        "type": "object"
      },
      "type": "function"
    }
  ]
}
```

### 回覆（HTTP 200）

拿到工具結果，回答，這一輪結束。

```json
{
  "id": "resp_008b0a02cc660c9f016b18ff34c62087d1812f119770d1f2a4",
  "object": "response",
  "created_at": 1796800308,
  "status": "completed",
  "access_programs": null,
  "background": false,
  "completed_at": 1796800310,
  "content_filters": [
    {
      "blocked": false,
      "source_type": "prompt",
      "content_filter_raw": [],
      "content_filter_results": {},
      "content_filter_offsets": {
        "start_offset": 0,
        "end_offset": 448,
        "check_offset": 0
      }
    },
    {
      "blocked": false,
      "source_type": "completion",
      "content_filter_raw": [],
      "content_filter_results": {},
      "content_filter_offsets": {
        "start_offset": 0,
        "end_offset": 51,
        "check_offset": 0
      }
    }
  ],
  "error": null,
  "frequency_penalty": 0.0,
  "incomplete_details": null,
  "instructions": "你是一個簡潔的助理。需要資訊時使用工具，一次只查一個城市。每次呼叫工具之前，先簡短想一下下一步要做什麼。",
  "max_output_tokens": 16000,
  "max_tool_calls": null,
  "model": "gpt-6.1-sol",
  "moderation": null,
  "output": [
    {
      "id": "msg_008b0a02cc660c9f016b18ff3624a487d18cb3afc63e10a64c",
      "type": "message",
      "status": "completed",
      "content": [
        {
          "type": "output_text",
          "annotations": [],
          "logprobs": [],
          "text": "高雄現在 **27°C，晴天**；台北剛才查到 **18°C，小雨**。高雄比台北熱 **9°C**。"
        }
      ],
      "phase": "final_answer",
      "role": "assistant"
    }
  ],
  "parallel_tool_calls": true,
  "presence_penalty": 0.0,
  "previous_response_id": null,
  "prompt_cache_key": null,
  "prompt_cache_retention": "24h",
  "reasoning": {
    "context": "all_turns",
    "effort": "high",
    "mode": "standard",
    "summary": "detailed"
  },
  "safety_identifier": null,
  "service_tier": "default",
  "store": false,
  "temperature": 1.0,
  "text": {
    "format": {
      "type": "text"
    },
    "verbosity": "medium"
  },
  "tool_choice": "auto",
  "tool_usage": {
    "image_gen": {
      "input_tokens": 0,
      "input_tokens_details": {
        "image_tokens": 0,
        "text_tokens": 0
      },
      "output_tokens": 0,
      "output_tokens_details": {
        "image_tokens": 0,
        "text_tokens": 0
      },
      "total_tokens": 0
    },
    "web_search": {
      "num_requests": 0
    }
  },
  "tools": [
    {
      "type": "function",
      "description": "查詢城市目前的天氣",
      "name": "get_weather",
      "output_schema": null,
      "parameters": {
        "properties": {
          "city": {
            "description": "城市名稱",
            "type": "string"
          }
        },
        "required": [
          "city"
        ],
        "type": "object",
        "additionalProperties": false
      },
      "strict": true
    }
  ],
  "top_logprobs": 0,
  "top_p": 0.98,
  "truncation": "disabled",
  "usage": {
    "input_tokens": 299,
    "input_tokens_details": {
      "cache_write_tokens": 0,
      "cached_tokens": 0
    },
    "output_tokens": 40,
    "output_tokens_details": {
      "reasoning_tokens": 0
    },
    "total_tokens": 339
  },
  "user": null,
  "metadata": {}
}
```

