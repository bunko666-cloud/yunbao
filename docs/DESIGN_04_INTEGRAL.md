# 雲豹 0.4.0-dev 設計草案：不累計型時間積分與時間加權平均

> 撰寫：2026-12-17 臺北。待謙哥確認後動手實作。
> 來源：智慧燈具控制器（瞬時功率 W / 調光狀態，無線亂序到達，設備重啟與外部斷電空窗）這類「不累計」數值需要對時間積分算出能耗。

## 1. 狀態型別：直接沿用 `series_state`

不新增狀態型別。直接用既有的 `yunbao.series_agg(ts, value)`：
- 內部已處理無線亂序到達（依 `ts` 排序）、同時間重複去重、同時間不同值報錯、平行聚合。
- 狀態已可透過 `yunbao.explain(series_state)` 檢視。

## 2. 新增函式（三個）

```sql
yunbao.integral(
    s       yunbao.series_state,
    method  text     DEFAULT 'linear',     -- 'linear'（梯形）| 'locf'（左端點階梯）
    max_gap interval DEFAULT NULL,         -- 超過此間隔的段視為斷電/斷線空窗，跳過不積分；NULL 不限
    unit    interval DEFAULT '1 second'    -- 積分時間單位，例：W 配 '1 hour' 直接得 Wh
) -> float8

yunbao.time_weighted_avg(
    s       yunbao.series_state,
    method  text     DEFAULT 'linear',
    max_gap interval DEFAULT NULL
) -> float8

yunbao.bucket_integral(
    s       yunbao.series_state,
    start   timestamptz,
    stop    timestamptz,
    width   interval,
    method  text     DEFAULT 'linear',
    max_gap interval DEFAULT NULL,
    unit    interval DEFAULT '1 second'
) -> TABLE(
    bucket_start    timestamptz,
    bucket_end      timestamptz,
    integral        float8,
    covered_seconds float8,
    gap_seconds     float8,
    readings        bigint,
    status          text
)
```

## 3. 規則

- **兩種積分法**：
  - `'linear'`（預設，梯形）：連續訊號（瞬時功率 W、流量），區段 `[t0, t1]` 面積為 `(v0 + v1) / 2 * (t1 - t0) / unit`。
  - `'locf'`（左端點階梯）：狀態型訊號（開關、調光段位、設定功率），區段 `[t0, t1]` 面積為 `v0 * (t1 - t0) / unit`。
- **斷電 / 斷線空窗（`max_gap`）**：
  - 若相鄰兩點間隔 `t1 - t0 > max_gap`，這一段**不積分**（誠實，不把斷電 3 小時誤算成持續耗電），並把落在桶內的時間計入 `gap_seconds`。
  - `time_weighted_avg` 的分母是**有效覆蓋秒數**（扣除跳過的空窗），沒有任何有效區段時回 NULL。
- **桶的 `status` 優先順序**（對齊 `bucket_usage`）：
  - `no_data`（`covered_seconds = 0`） > `gap`（`gap_seconds > 0`） > `partial`（桶內有效覆蓋時間小於桶寬，例如頭尾超出資料範圍） > `ok`（整個桶完整覆蓋）。
- **單一讀數或沒有有效區段**：`integral`、`time_weighted_avg` 回 NULL；`bucket_integral` 該桶 `integral` 為 NULL、`status` 為 `'no_data'`。
- **錯誤與提示**：未知 `method`、非正 `unit` / `width`、負 `max_gap` 一律報 ERROR 並附英文 HINT。

## 4. 版本規劃

- git 分支：`dev-0.4`（或直接在 `main` 標 `0.4.0-dev`）。
- `Cargo.toml` 與 `yunbao.control` 改為 `0.4.0-dev`；正式升級腳本與 `META.json` 等發行定案時再定。
