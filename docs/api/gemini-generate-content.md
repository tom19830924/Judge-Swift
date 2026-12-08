# Gemini 原生 API（`generateContent`）

2026-12-08 經過 mixroute 實測，模型 `gemini-4-argon`，非串流。下面的 JSON 都是實際送出和收到的內容，太長的推理摘要和簽章截短並標上原本的長度。

## 端點

```
POST https://api.mixroute.ai/v1/models/{model}:generateContent
x-goog-api-key: <key>
Content-Type: application/json
```

- **模型名稱放在網址裡**，不在 body
- Google 官方的路徑是 `/v1beta/models/{model}:generateContent`。mixroute 的 v1beta 線路會回憑證錯誤（`failed to decode credentials file`），要用 `/v1`
- 驗證是 `x-goog-api-key`，不是 Bearer

## 請求參數

必填：

- `contents`：對話歷史，每則是 `{"role": "user" | "model", "parts": [...]}`。模型那一方的角色叫 `model`，不叫 `assistant`

我們會用到的選填：

- `systemInstruction`：系統提示，格式是 `{"parts": [{"text": "…"}]}`
- `tools`：`[{"functionDeclarations": [...]}]`，每個工具有 `name`、`description`、`parameters`（JSON Schema）。注意外面多包了一層 `functionDeclarations`
- `generationConfig.maxOutputTokens`：最多產生多少 token
- `generationConfig.thinkingConfig`：`thinkingLevel` 是推理強度（例如 `low`、`medium`、`high`）；`includeThoughts: true` 才會回推理摘要

## 範例：兩步工具迴圈

題目要模型先查天氣、再做計算。第 1 次請求模型決定呼叫工具，第 2 次帶上工具結果，模型推理後回答。

### 第 1 次請求

```json
{
  "systemInstruction": {
    "parts": [
      {
        "text": "你是一個簡潔的助理。需要資訊時使用工具。"
      }
    ]
  },
  "contents": [
    {
      "role": "user",
      "parts": [
        {
          "text": "查台北現在的氣溫，然後算出「氣溫的三次方除以 37 的餘數」，最後用一句話告訴我天氣和答案。"
        }
      ]
    }
  ],
  "tools": [
    {
      "functionDeclarations": [
        {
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
            ]
          }
        }
      ]
    }
  ],
  "generationConfig": {
    "maxOutputTokens": 4096,
    "thinkingConfig": {
      "includeThoughts": true,
      "thinkingLevel": "high"
    }
  }
}
```

### 第 1 次回覆

模型先推理（`thought: true` 的那段是摘要），再呼叫工具。`thoughtSignature` 掛在工具呼叫那個 part 上。

```json
{
  "candidates": [
    {
      "content": {
        "parts": [
          {
            "text": "Okay, here's my thought process on how I'd approach this.\n\n*…（共 1328 字）",
            "thought": true
          },
          {
            "functionCall": {
              "name": "get_weather",
              "args": {
                "city": "台北"
              },
              "id": "call_16241324405154714549"
            },
            "thoughtSignature": "EpQECpEEAVjVB3swlqjD1wHw9FtTOhGhAZFskU+LEJ/HmauFq163cVfVVg++…（共 716 字）"
          }
        ],
        "role": "model"
      },
      "finishReason": "STOP",
      "index": 0,
      "finishMessage": "Model generated function call(s)."
    }
  ],
  "usageMetadata": {
    "promptTokenCount": 135,
    "candidatesTokenCount": 22,
    "totalTokenCount": 255,
    "promptTokensDetails": [
      {
        "modality": "TEXT",
        "tokenCount": 135
      }
    ],
    "candidatesTokensDetails": [
      {
        "modality": "TEXT",
        "tokenCount": 22
      }
    ],
    "thoughtsTokenCount": 98,
    "serviceTier": "standard"
  },
  "modelVersion": "gemini-4-argon",
  "responseId": "PrUXa6iSBIqjo_UPx6GP6Q4"
}
```

### 第 2 次請求

其他參數跟第 1 次一樣，只有 `contents` 多了兩則：上一次回覆的 `content` 原樣當成 `model` 訊息，再加一則 `user` 訊息放工具結果。

```json
{
  "contents": [
    {
      "role": "user",
      "parts": [
        {
          "text": "查台北現在的氣溫，然後算出「氣溫的三次方除以 37 的餘數」，最後用一句話告訴我天氣和答案。"
        }
      ]
    },
    {
      "parts": [
        {
          "text": "Okay, here's my thought process on how I'd approach this.\n\n*…（共 1328 字）",
          "thought": true
        },
        {
          "functionCall": {
            "name": "get_weather",
            "args": {
              "city": "台北"
            },
            "id": "call_16241324405154714549"
          },
          "thoughtSignature": "EpQECpEEAVjVB3swlqjD1wHw9FtTOhGhAZFskU+LEJ/HmauFq163cVfVVg++…（共 716 字）"
        }
      ],
      "role": "model"
    },
    {
      "role": "user",
      "parts": [
        {
          "functionResponse": {
            "name": "get_weather",
            "id": "call_16241324405154714549",
            "response": {
              "city": "台北",
              "temp_c": 18,
              "condition": "小雨"
            }
          }
        }
      ]
    }
  ]
}
```

### 第 2 次回覆

這次 `thoughtSignature` 掛在最後的文字 part 上。

```json
{
  "candidates": [
    {
      "content": {
        "parts": [
          {
            "text": "**My Computational Thoughts on the Weather in Taipei**\n\nOkay…（共 1152 字）",
            "thought": true
          },
          {
            "text": "台北現在下著小雨、氣溫為 18°C，將氣溫的三次方除以 37 後的餘數是 23。",
            "thoughtSignature": "ErYKCrMKAVjVB3u7Kxg4yxRaIReO/cm3l8r4IamNBWzAptHaJyzfnx9AsBjL…（共 1784 字）"
          }
        ],
        "role": "model"
      },
      "finishReason": "STOP",
      "index": 0
    }
  ],
  "usageMetadata": {
    "promptTokenCount": 287,
    "candidatesTokenCount": 39,
    "totalTokenCount": 887,
    "promptTokensDetails": [
      {
        "modality": "TEXT",
        "tokenCount": 287
      }
    ],
    "candidatesTokensDetails": [
      {
        "modality": "TEXT",
        "tokenCount": 39
      }
    ],
    "thoughtsTokenCount": 561,
    "serviceTier": "standard"
  },
  "modelVersion": "gemini-4-argon",
  "responseId": "SLUXa73xCYago_UPn8Oa0QU"
}
```

## 回覆欄位

**`candidates[0].content.parts`**：一個陣列，每個 part 依有哪個欄位區分：

- `text`：文字
- `text` 加上 `thought: true`：推理摘要，不是回答
- `functionCall`：工具呼叫。`name`、`args`（**物件**）、`id`
- `thoughtSignature`：**不是獨立的 part**，而是附加在某個 part 上的欄位。實測第一次附在 `functionCall` 上，第二次附在最後的文字上

**`finishReason`**：

- `STOP`：正常結束。**呼叫工具時也是 `STOP`**，沒有像 Anthropic 那樣的 `tool_use`，要看 parts 裡有沒有 `functionCall` 來判斷
- `MAX_TOKENS`：被截斷
- 其他：`SAFETY`、`RECITATION` 等，表示被擋下

**`usageMetadata`**：

- `promptTokenCount`：送進去的 token
- `candidatesTokenCount`：產生的回答 token，**不含**推理
- `thoughtsTokenCount`：推理的 token，另外算
- `totalTokenCount`：上面三個加總
- 命中快取時會多一個 `cachedContentTokenCount`

## 歷史怎麼帶回去

- 上一次回覆的 `candidates[0].content`（`role: "model"` 加上 `parts`）**整個原樣**接到 `contents` 後面
- `thoughtSignature` 要留在原本那個 part 上、**一字不改**送回。Gemini 在同一輪工具迴圈裡要求要送回，少了可能會回 400
- 工具結果放在下一則 `role: "user"` 訊息裡，每個結果一個 `functionResponse` part：`name` 是工具名稱，`id` 對應 `functionCall.id`，`response` 是**物件**（不是字串）
- 這次實測把推理摘要（`thought: true` 的 part）也一起送回去，沒有被拒絕

## 實測觀察（mixroute）

- `functionCall` 有 `id`（`call_` 開頭）。Google 舊版的原生格式沒有這個欄位，只靠 `name` 對應
- 同一個請求有時回 500「`failed to decode credentials file`」，重送就過，看起來是 mixroute 後面有好幾條線路，其中有壞的
- 速度慢：每次請求大約 5～20 秒
- 第一次的回覆多了一個 `finishMessage: "Model generated function call(s)."`，不是每次都有
