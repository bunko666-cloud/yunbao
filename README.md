<p align="center">
  <img src="assets/yunbao-logo.png" alt="yunbao (雲豹) logo" width="220" />
</p>

<h1 align="center">雲豹 yunbao</h1>

<p align="center">
  給累計讀數與時序訊號用的 PostgreSQL 19 擴充（Rust / pgrx，<code>0.4.0</code>）
</p>

---

**雲豹（yunbao）** 專注在真實世界裡最常踩坑的儀表與時序資料問題：無線亂序到達、批次重跑重複、抄表時間抖動、設備重啟與換表空窗、計數器溢位回繞（wrap / rollover）、跨時區與日光節約時間，以及瞬時功率對時間的誠實積分。

## 核心能力

- **累計計數器（`counter_agg` / `rollup`，支援 `float8` 與精確 `bigint`/`int4` 多載）**：依時間排序、支援 `reset` 與 `ignore` 政策、換表 `epoch` 感知、計數器溢位回繞（`rollover_max` + `rollover_step` + `rollover_near_max` / `rollover_near_zero`），並可存表後以 `rollup` 安全合併（預設拒絕重疊與不相鄰，或明示 `skip_identical` / `skip` / `bridge`）。
- **時間桶用量與需量（`counter_series_agg` / `bucket_usage` / `bucket_usage_ranges` / `bucket_demand`）**：支援名目格點對齊（`snap` / `snap_tolerance`）、大缺口模式（`on_gap => 'interpolate' | 'null'`）、`unknown_seconds`、`rollover_count` 與分級 `status`（`no_data > epoch_change > gap > partial > ok`）。
- **不累計訊號時間積分與門檻超標時數（`series_agg` / `integral` / `time_weighted_avg` / `bucket_integral` / `time_in_range` / `bucket_time_in_range`）**：支援梯形（`linear`，含精確交點插值）與階梯（`locf`）、自訂時間單位（例如 W 配 `'1 hour'` 直接得 Wh），並在間隔超過 `max_gap` 時誠實跳過斷電空窗。
- **離散狀態持續時間（`state_agg` / `state_duration` / `bucket_state_duration`）**：統計 `UP`/`DEGRADED`/`DOWN` 或 `ON`/`OFF` 等狀態各維持多久，斷線空窗誠實歸入 `is_unknown = true`。
- **陣列壓縮表直算（`series_from_arrays` / `state_from_arrays` / `counter_from_arrays`）**：針對 `array_agg()` 壓縮存表的 `(ts[], val[])` 欄位，免 `unnest()` 展開直接運算。
- **固定格點重取樣與資料品質（`resample` / `quality_agg`）**：LOCF / 線性重取樣與陳舊值留空；偵測缺口、負差、單點突波（支援 `delta` 與 `rate` 兩種模式）與凹陷。
- **時區與日光節約時間（`time_bucket` / `time_bucket_range`）**：日、月依牆鐘切，純時間寬度依絕對時間切；附語意一致的 Rust 交叉驗證版 `time_bucket_rs`。
- **可讀除錯狀態（`explain`）**：任何狀態皆可輸出固定 UTC 的 `jsonb` 檢視內容。

## 快速上手

```sql
CREATE EXTENSION yunbao;
SELECT yunbao.yunbao_version();  -- 0.4.0
```

### 1. 累計計數器（含 32-bit 封包溢位回繞與亂序到達）

```sql
SELECT yunbao.delta(cs)          AS total_pkts,
       yunbao.rollover_count(cs) AS wraps,
       yunbao.drops(cs)          AS non_wrap_drops
FROM (
  SELECT yunbao.counter_agg(ts, rx_pkts, 'reset', NULL, NULL,
                            4294967295, 1, 100000, 100000) AS cs
  FROM (VALUES
    ('2026-12-17 00:03+08'::timestamptz, 500::float8),
    ('2026-12-17 00:01+08', 4294966000),
    ('2026-12-17 00:04+08', 1200),
    ('2026-12-17 00:02+08', 4294966800),
    ('2026-12-17 00:05+08', 300)
  ) v(ts, rx_pkts)
) q;
-- total_pkts = 2796, wraps = 1, non_wrap_drops = 1
```

### 2. 不累計瞬時功率（跳過斷電空窗，W 直接積出 Wh）

```sql
SELECT yunbao.integral(s, 'linear', '45 minutes', '1 hour') AS wh,
       yunbao.time_weighted_avg(s, 'linear', '45 minutes')  AS avg_watts
FROM (
  SELECT yunbao.series_agg(ts, watts) AS s
  FROM (VALUES
    ('2026-12-17 00:00+08'::timestamptz, 100::float8),
    ('2026-12-17 00:30+08', 200),
    ('2026-12-17 01:00+08', 200),
    -- 01:00..03:00 外部斷電 2 小時（> 45 minutes，跳過不積分）
    ('2026-12-17 03:00+08',  50),
    ('2026-12-17 03:30+08',  50),
    ('2026-12-17 04:00+08',  50)
  ) v(ts, watts)
) q;
-- wh = 225, avg_watts = 112.5
```

## 文件與應用案例

- **使用手冊**：[`docs/MANUAL.md`](docs/MANUAL.md)
- **自包含應用案例與功能測試（S01–S16）**：[`scenarios/examples/`](scenarios/examples/)
  - 涵蓋：格點對齊、批次重跑去重、TOU 時間電價、非相鄰 `skip` vs `bridge`、斷線補傳品質檢查、換表空窗、需量 `on_gap`、跨國 DST、`explain()` 除錯、智慧燈具累計＋瞬時雙對照、32-bit 網卡 wrap、PostgreSQL `pg_stat_database` 監控、冷鏈溫控超標時數、主機 SLO 狀態持續時間、64-bit 超過 \(2^{53}\) 精確計數器，以及 `array_agg()` 壓縮表免展開直算。
- **Python / NumPy 獨立數學對照腳本**：[`scenarios/oracle_compare.py`](scenarios/oracle_compare.py)（使用 `numpy.trapezoid` 與獨立參考實作進行亂序隨機比對）。
  - 在任何已安裝 `yunbao` 的 PostgreSQL 19 資料庫執行全部案例：
    ```bash
    ./scenarios/examples/run_all.sh <your_database>
    ```

## Contributors（作者與貢獻者）

本專案由人類與 AI 共同設計、實作與驗證，完整說明見 [`CONTRIBUTORS.md`](CONTRIBUTORS.md)：

- **kanazawa bunko（張友謙）**（[@bunko666-cloud](https://github.com/bunko666-cloud)）
- **Grok Bot（RustBoy）**

## 授權

採用 [PostgreSQL License](LICENSE)。

## 0.4.0 新增功能
- **時間區間與離散狀態**：`time_in_range` / `bucket_time_in_range`、`state_agg` / `state_duration` / `bucket_state_duration` / `state_episodes`
- **精確 64 位元整數計數器**：`counter_agg(timestamptz, bigint|int4)`（`i128` 精確運算回傳 `numeric`，無 `float8` \(2^{53}\) 精度遺失）
- **陣列封裝直接入口**：`series_from_arrays`、`state_from_arrays`、`counter_from_arrays`
- **ASOF / 趨勢 / 降採樣 / 統計**：`value_at` / `values_at` / `state_at`、`linear_trend` / `predict_at`、`lttb`、`bucket_ohlc` / `time_weighted_stats`
- **驗證規模**：21 支真實情境 SQL 案例（`S01`–`S21`）＋ Python/NumPy 亂序隨機對照驗證器（`scenarios/oracle_compare.py`）
