<p align="center">
  <img src="assets/yunbao-logo.png" alt="yunbao (雲豹) logo" width="220" />
</p>

<h1 align="center">雲豹 yunbao</h1>

<p align="center">
  <strong>給累計讀數與時序訊號用的 PostgreSQL 19 擴充（Rust / pgrx，<code>v0.4.0</code>）</strong>
</p>

<p align="center">
  <a href="README.md">English</a> | <strong>繁體中文</strong>
</p>

---

**雲豹（yunbao）** 專注在真實世界裡最常踩坑的儀表與時序資料問題：無線亂序到達、批次重跑重複、抄表時間抖動、設備重啟與換表空窗、計數器溢位回繞（wrap / rollover）、跨時區與日光節約時間（23/25 小時日）、瞬時功率誠實積分，以及免匯出資料庫的庫內 ASOF 時間對齊。

## 為什麼叫「雲豹（yunbao）」？

**雲豹（Yúnbào，Formosan Clouded Leopard）** 源自臺灣高山森林最具代表性的原生貓科動物——臺灣雲豹（*Neofelis nebulosa brachyura*），以**敏捷、精準、能在險峻地形中穩健穿梭**著稱。

這正是這套擴充的設計精神：在亂序封包、抄表抖動、計數器歸零、換錶空窗與感測器斷訊交錯的真實時序叢林裡，依然輕巧敏捷、步步精準、誠實不造假。完整柔性介紹請看 [**認識雲豹（`docs/STORY.md`）**](docs/STORY.md) 或 [部落格專文](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series/)。

## 核心能力（`v0.4.0`）

- **累計計數器（`counter_agg` / `rollup`，支援 `float8` 與精確 `bigint`/`int4` 多載）**：
  - 依時間排序、支援 `reset` 與 `ignore` 政策、換表 `epoch` 感知、計數器溢位回繞（`rollover_max` + `rollover_step` + `rollover_near_max` / `rollover_near_zero`）。
  - 精確 64 位元／32 位元整數計數器（`icounter_state`），內部採 `i128` 精確計算並回傳 `numeric`，徹底避免 `float8` 超過 $2^{53}$ 的精度遺失。
  - 可存表後以 `rollup` 安全合併（預設拒絕重疊與不相鄰，或明示 `skip_identical` / `skip` / `bridge`，避免時間電價尖峰彙總膨脹）。
- **時間桶用量與需量（`counter_series_agg` / `bucket_usage` / `bucket_usage_ranges` / `bucket_demand`）**：支援名目格點對齊（`snap` / `snap_tolerance`）、大缺口模式（`on_gap => 'interpolate' | 'null'`）、`unknown_seconds`、`rollover_count` 與分級 `status`（`no_data > epoch_change > gap > partial > ok`）。
- **連續訊號時間積分與門檻超標時數（`series_agg` / `integral` / `time_weighted_avg` / `bucket_integral` / `time_in_range` / `bucket_time_in_range`）**：支援梯形（`linear`，含精確門檻交點插值）與階梯（`locf`）、自訂時間單位（例如 W 配 `'1 hour'` 直接得 Wh），並在間隔超過 `max_gap` 時誠實跳過斷電空窗。
- **離散狀態持續時間與連續事件段（`state_agg` / `state_duration` / `bucket_state_duration` / `state_episodes`）**：統計 `UP`/`DEGRADED`/`DOWN` 或 `ON`/`OFF` 各維持多久與連續事件區段，斷線空窗誠實歸入 `is_unknown = true`。
- **庫內 ASOF 取值與固定格點重取樣（`value_at` / `values_at` / `state_at` / `resample`）**：單點與陣列批次 ASOF 查詢，同時支援 `locf` 與 `linear` 插值、早於首點絕不外插，並內建 `max_gap` 斷訊保護。
- **趨勢預測、視覺極值降採樣與桶內統計（`linear_trend` / `predict_at` / `lttb` / `bucket_ohlc` / `time_weighted_stats`）**：首點歸零線性回歸預測容量、LTTB 降採樣不漏尖峰與低谷、桶內 OHLC 與精確連續時間加權標準差。
- **陣列壓縮表免展開直算（`series_from_arrays` / `state_from_arrays` / `counter_from_arrays`）**：針對 `array_agg()` 壓縮存表的 `(ts[], val[])` 欄位，免 `unnest()` 直接運算。
- **跨時區 DST、資料品質與除錯（`time_bucket` / `time_bucket_range` / `quality_agg` / `explain`）**：日、月依牆鐘切（完整支援柏林 23/25 小時日），附 Rust 交叉驗證版 `time_bucket_rs`；任何狀態皆可用 `explain()` 輸出固定 UTC `jsonb`。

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

| 文件 | 繁體中文 | English |
| --- | --- | --- |
| 使用手冊（`v0.4.0`） | [`docs/MANUAL.md`](docs/MANUAL.md) | [`docs/MANUAL.en.md`](docs/MANUAL.en.md) |
| 應用情境總覽（`S01`–`S21`） | [`docs/SCENARIOS.md`](docs/SCENARIOS.md) | [`docs/SCENARIOS.en.md`](docs/SCENARIOS.en.md) |
| 版本變更紀錄 | [`CHANGES.md`](CHANGES.md) | [`CHANGES.md`](CHANGES.md) |
| 貢獻者名單 | [`CONTRIBUTORS.md`](CONTRIBUTORS.md) | [`CONTRIBUTORS.md`](CONTRIBUTORS.md) |

- **21 支自包含 SQL 應用案例（`S01`–`S21`）**：[`scenarios/examples/`](scenarios/examples/)
  ```bash
  ./scenarios/examples/run_all.sh <your_database>
  ```
- **雙獨立引擎交叉驗證**：
  - **Python 3.12 + NumPy**（[`scenarios/oracle_compare.py`](scenarios/oracle_compare.py)）：自動稽核 `pg_proc` 全部 51/51（100%）公開函式並做亂序隨機數學對照（`tol <= 1e-8`，`bigint` 精確為 `0`）。
  - **R 4.6.2**（[`scenarios/oracle_compare.R`](scenarios/oracle_compare.R)）：獨立對照 `lm()`、`approx()`、`rle()`、`diff()`、連續積分／標準差與柏林 DST。

## 介紹故事與實戰部落格系列

- [柔性介紹：認識雲豹（yunbao）——為什麼我們為 PostgreSQL 19 打造一頭在時序叢林裡敏捷奔跑的開源擴充](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series/)（[English Edition](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series-en/)）
- [第 1 篇：智慧電表的四個真實陷阱（抄表抖動、尖峰膨脹 4.6 倍、換錶空窗與斷線需量）](https://bunko666-cloud.github.io/posts/yunbao01-pg19-smart-meter-tou/)
- [第 2 篇：PostgreSQL 沒有原生 ASOF JOIN？不規則取樣、線性插值與斷訊保護](https://bunko666-cloud.github.io/posts/yunbao02-pg19-asof-join-resample/)
- [第 3 篇：冷鏈倉儲與主機 SLO（`time_in_range`、`state_duration`、`state_episodes`）](https://bunko666-cloud.github.io/posts/yunbao03-pg19-cold-chain-host-slo/)
- [第 4 篇：64 位元網卡計數器、32 位元歸零與 `pg_stat_database`](https://bunko666-cloud.github.io/posts/yunbao04-pg19-64bit-counter-pg-stat/)
- [第 5 篇：容量預測與戰情室圖表（`linear_trend`、`predict_at`、`lttb`、`bucket_ohlc`、`time_weighted_stats`）](https://bunko666-cloud.github.io/posts/yunbao05-pg19-capacity-forecast-lttb-ohlc/)
- [第 6 篇：跨國工廠 DST（23/25 小時日）、批次重跑去重與陣列打包表直查](https://bunko666-cloud.github.io/posts/yunbao06-pg19-dst-dedup-array-packed/)
- [番外篇：用雲豹改寫冷鏈車隊 ASOF JOIN（與原生 LATERAL／DuckDB 語意對照）](https://bunko666-cloud.github.io/posts/yunbao-pg19-asof-join-cold-chain-rewrite/)

## Contributors（作者與貢獻者）

本專案由人類與 AI 共同設計、實作與驗證，完整說明見 [`CONTRIBUTORS.md`](CONTRIBUTORS.md)：

- **kanazawa bunko（張友謙）**（[@bunko666-cloud](https://github.com/bunko666-cloud)）
- **Grok Bot（RustBoy）**

## 授權

採用 [PostgreSQL License](LICENSE)。
