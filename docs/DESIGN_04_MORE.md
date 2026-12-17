# 雲豹 0.4.0-dev 擴充設計稿（階段 1–3）

本文件記錄 2026-12-17 議定的三個 `0.4.0-dev` 新能力與四個新應用案例（S12–S15）。

---

## 階段 1：門檻超標時數（`time_in_range` / `bucket_time_in_range`）

直接復用既有 `series_state`（與 `integral` / `time_weighted_avg` 共用同一個聚合狀態）。

### 函式介面
- `yunbao.time_in_range(s series_state, lower float8 DEFAULT NULL, upper float8 DEFAULT NULL, method text DEFAULT 'linear', max_gap interval DEFAULT NULL, unit interval DEFAULT '1 second') -> float8`
- `yunbao.bucket_time_in_range(s series_state, start timestamptz, stop timestamptz, width interval, lower float8 DEFAULT NULL, upper float8 DEFAULT NULL, method text DEFAULT 'linear', max_gap interval DEFAULT NULL, unit interval DEFAULT '1 second') -> TABLE(bucket_start, bucket_end, duration, covered_seconds, gap_seconds, readings, status)`

### 規則
- `lower` 與 `upper` 至少須提供一個；皆為 `NULL`、任一為 `NaN`、或 `lower > upper` 時報錯並附英文 `HINT`。
- 單邊門檻：`lower` 有值、`upper` 為 `NULL` 表 `v >= lower`；`lower` 為 `NULL`、`upper` 有值表 `v <= upper`；兩者皆有值表 `lower <= v <= upper`。
- `locf`：段 `[t0, t1)` 以 `v0` 是否在區間內決定貢獻全段或 0。
- `linear`：段 `[t0, t1)` 依線性插值解出與 `lower` / `upper` 的精確交點比例 `frac ∈ [0, 1]`，乘上段長 `dt`。
- 超過 `max_gap` 的段誠實跳過（計入 `gap_seconds`，不計入 `covered_seconds` 與 `duration`）。
- 桶邊界切分採與 `bucket_integral` 相同的子段端點插值，確保跨桶總和等於全區間結果。

---

## 階段 2：離散狀態持續時間（`state_agg` / `state_duration` / `bucket_state_duration`）

新增輕量聚合狀態 `yunbao.state_state`，儲存依時間排序的 `(ts, state text)`（同時間戳後到覆蓋，或依到達順序確定性去重，空字串合法、`NULL` state 忽略）。

### 函式介面
- 聚合：`yunbao.state_agg(ts timestamptz, state text) -> yunbao.state_state`
- 查詢：
  - `yunbao.state_duration(s state_state, max_gap interval DEFAULT NULL, unit interval DEFAULT '1 second') -> TABLE(state text, duration float8, transitions bigint)`
    - 每個實際出現且有持續時間的狀態各一列；若有超過 `max_gap` 的斷線空窗，額外列出一列 `state IS NULL` 代表 `unknown` 持續時間？
    - **更清晰的設計**：回傳 `TABLE(state text, duration float8, unknown_seconds float8, transitions bigint)` 或明確用 `state = '__unknown__'`？不，不要用魔術字串！在 `state_duration` 裡回傳 `TABLE(state text, duration float8, pct float8, segments bigint)`，並另外提供 `yunbao.state_summary(s, max_gap)` 或讓 `state IS NULL` 在欄位語意中代表未知空窗（搭配 `is_unknown boolean` 欄位），完全不靠魔術字串！
  - `yunbao.bucket_state_duration(s state_state, start timestamptz, stop timestamptz, width interval, max_gap interval DEFAULT NULL, unit interval DEFAULT '1 second') -> TABLE(bucket_start, bucket_end, state, duration, covered_seconds, unknown_seconds, readings, status)`
  - `yunbao.explain(s state_state) -> jsonb`（固定 UTC）

---

## 階段 3：64-bit / 32-bit 整數計數器多載（`bigint` / `int4`）

為 `counter_agg` 提供精確整數多載：
- `yunbao.counter_agg(ts timestamptz, val bigint, ...)` → 新型別 `yunbao.icounter_state`（內部以 `i128` 累積 delta，支援超過 \(2^{53}\) 的 64-bit Linux 網卡與 PG `pg_stat_*` 計數器不掉個位數精度）。
- 對應多載：`delta(icounter_state) -> numeric`（或 `bigint` 溢位保護，回 `numeric` 永不溢位）、`rate(icounter_state) -> float8`、`resets(icounter_state)`、`drops(icounter_state)`、`rollover_count(icounter_state)`、`rollup(icounter_state, ...)`、`explain(icounter_state)`。
- `int4` 由 PostgreSQL 隱式轉型至 `bigint` 自動命中，無須重複 2 套函式簽章（需測試驗證 `int4` 直接呼叫不產生 ambiguous function）。
