# Telegram 實機測試：Gemini 和其他模型接力

10 輪，只用 mixroute 的三個模型，Gemini 上場 5 次。重點是 Gemini 跟別家互相接手：接別家的工具紀錄、
別家接 Gemini 的工具紀錄、Gemini 連續兩輪（自己的簽章要送回）、Gemini 一次多個工具、
Gemini 問 ask 由別家回答、別家問 ask 由 Gemini 回答。

同樣的 10 輪也寫成了自動測試 `Tests/JudgeKitTests/LiveCrossTest.swift`（假的 Telegram、真的模型）。
它不讀設定檔的模型，自己用 mixroute 的 key 組出三個模型，`/providers 1`～`3` 就是 Claude、GPT、Gemini。
手動在 Telegram 測的話，設定檔要有三家服務商，分別用這三個模型：

```
JUDGE_LIVE=1 swift test --filter LiveCrossTest
JUDGE_LIVE=1 JUDGE_LIVE_RUNS=3 swift test --filter LiveCrossTest   # 連跑 3 次
```

手動在 Telegram 測的話，每一輪的做法都一樣：先打 `/providers 幾號`，再貼「要輸入的話」或按按鈕。

## 模型編號

| 號碼 | 模型 |
|---|---|
| 1 | m-Claude（mixroute） |
| 2 | m-GPT（mixroute） |
| 3 | m-Gemini（mixroute） |

## 每次測試前

先在終端機清掉上次的檔案：

```
rm -rf /tmp/mg
```

## 答案總表

- 暗號：**紅狐73**
- a = 12、b = 34、c = 46、d = 92
- c² mod 17 = **8**
- a 改成 100 之後，重算 d = **180**，d mod 7 = **5**

## 每一輪都要注意

- log 裡不應該出現 400（簽章或推理被拒絕）。
- mixroute 的 Gemini 常回 500（`failed to decode credentials file`）。遇到就**再送一次同一段話**；
  按按鈕的那輪就自己打按鈕上的字重送。**一定要重試成功才往下做**，並記下第幾輪、重試幾次。
- 「同一步」的意思是模型在一次回覆裡同時呼叫好幾個工具，要看 log 確認，不是看它最後的文字。
- 題目指定用 `read_file`、`write_file` 的輪次，模型改用 `run_command` 就算沒測到。

---

## 第 1 輪 — m-Gemini（開場）

```
/new
```
```
/providers 3
```
```
暗號是「紅狐73」，請記住，不要寫進任何檔案。接著用 write_file 工具在 /tmp/mg/ 裡逐一建立兩個檔：a.txt 內容是 12，b.txt 內容是 34（write_file 會自動建立資料夾，不要用 run_command）。一次只建一個檔，建好一個再建下一個。
```

**測什麼**：Gemini 開場、一步一個工具的迴圈。

**預期**：分 2 次各呼叫一次 `write_file`；a = 12、b = 34。

## 第 2 輪 — m-Claude（接 Gemini 的工具紀錄）

```
/providers 1
```
```
請在同一步裡同時呼叫兩次 read_file，讀 /tmp/mg/a.txt 和 b.txt，再用 write_file 把兩個數字的和寫進 /tmp/mg/c.txt。
```

**測什麼**：Claude 接手 Gemini 留下的工具呼叫和結果（Gemini 的簽章不能送給 Claude）。

**預期**：一次回覆裡 2 個 `read_file`；c.txt = **46**。

## 第 3 輪 — m-Gemini（接 Claude 的工具紀錄）

```
/providers 3
```
```
用 read_file 讀 /tmp/mg/c.txt，核對它是不是 a 加 b。再算 c 的平方除以 17 的餘數，寫出過程。
```

**測什麼**：Gemini 接手 Claude 的工具紀錄（Claude 的推理簽章不能送給 Gemini）。

**預期**：讀到 46、說正確；46² = 2116，餘數 **8**。

## 第 4 輪 — m-Gemini（連續第二輪）

不用換模型，直接貼：

```
請在同一步裡同時呼叫三次 read_file，讀 /tmp/mg/a.txt、b.txt、c.txt，不要用 run_command。再用 write_file 把三個數字的和寫進 /tmp/mg/d.txt。
```

**測什麼**：Gemini 連續兩輪，上一輪自己的簽章要原樣送回；一次多個工具（只有第一個呼叫帶簽章）。

**預期**：一次回覆裡 3 個 `read_file`；d.txt = **92**。

## 第 5 輪 — m-GPT（純推理，讀 Gemini 的紀錄）

```
/providers 2
```
```
這一輪不要用工具。憑前面的對話告訴我：暗號、c、d，還有第 3 輪算出的餘數。
```

**測什麼**：別家讀懂 Gemini 連續兩輪留下的紀錄。

**預期**：沒有工具呼叫；紅狐73、c = 46、d = 92、餘數 8。

## 第 6 輪 — m-Gemini（工具出錯 + Gemini 問 ask）

```
/providers 3
```
```
先用 read_file 讀 /tmp/mg/x.txt，不要用 run_command。然後用 ask 工具問我要不要把 a.txt 改成 100，選項是「要」和「不要」。
```

**測什麼**：Gemini 的工具出錯；Gemini 用 ask 結束這一輪。

**預期**：`read_file` 回錯誤（檔案不存在），它要說出來；接著出現「要」「不要」兩個按鈕，這一輪就停住。

## 第 7 輪 — m-Claude（回答 Gemini 的 ask）

```
/providers 1
```

然後**按「要」按鈕**。

**測什麼**：別家接手 Gemini 的 ask。

**預期**：a.txt 改成 **100**。

## 第 8 輪 — m-GPT（問 ask，下一輪交給 Gemini）

```
/providers 2
```
```
用 ask 工具問我：要不要用 a、b、c 現在的值重算 d，並寫回 /tmp/mg/d.txt？選項是「要」和「不要」。
```

**測什麼**：別家用 ask 結束，下一輪由 Gemini 接。

**預期**：出現「要」「不要」兩個按鈕，這一輪就停住。

## 第 9 輪 — m-Gemini（回答別家的 ask）

```
/providers 3
```

然後**按「要」按鈕**。

**測什麼**：Gemini 接手別家的 ask（之前就是在這種情況失敗的）；接著用工具做完。

**預期**：讀 a、b、c（100、34、46），d.txt 改成 **180**。

## 第 10 輪 — m-Claude（總結）

```
/providers 1
```
```
這一輪不要用工具，憑前面的對話回答：暗號、a、b、c、d 現在各是多少，算 d 除以 7 的餘數，再列出這段對話裡每一輪是做了什麼。
```

**測什麼**：長距離記憶、跨好幾次換模型之後的整段回顧。

**預期**：沒有工具呼叫；紅狐73、a = 100、b = 34、c = 46、d = 180、餘數 **5**。

---

## 測完核對檔案

```
for f in /tmp/mg/*.txt; do echo "$f: $(cat "$f")"; done
```

應該看到：

```
/tmp/mg/a.txt: 100
/tmp/mg/b.txt: 34
/tmp/mg/c.txt: 46
/tmp/mg/d.txt: 180
```

不應該有 x.txt。
