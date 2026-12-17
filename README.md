<p align="center">
  <img src="assets/yunbao-logo.png" alt="yunbao (雲豹) logo" width="220" />
</p>

<h1 align="center">yunbao (雲豹)</h1>

<p align="center">
  <strong>Time-series, counter, and state analytics extension for PostgreSQL 19 (Rust / pgrx, <code>v0.4.0</code>)</strong>
</p>

<p align="center">
  <strong>English</strong> | <a href="README.zh-TW.md">繁體中文</a>
</p>

---

**yunbao (雲豹)** is a PostgreSQL 19 extension written in Rust (`pgrx`) focused on real-world telemetry, utility metering, and operational time-series pitfalls: out-of-order wireless packets, duplicate batch replays, clock jitter, meter replacements, counter wraparound/rollover, Daylight Saving Time (23h/25h days), honest gap handling, and in-database ASOF lookups without exporting data to external engines.

## Why "yunbao" (雲豹)?

**Yúnbào (雲豹)** literally means **Clouded Leopard** in Mandarin — specifically inspired by the **Formosan Clouded Leopard** (*Neofelis nebulosa brachyura*), an iconic native wild cat of Taiwan's mountain forests, renowned for its agility, balance, and precision across rugged terrain.

That is the spirit behind this extension: moving swiftly and accurately through the messy, jagged terrain of real-world time-series data — out-of-order packets, clock jitter, counter rollovers, meter swaps, and sensor outages — without losing footing or fabricating numbers. Read the full story in [**Meet yunbao (`docs/STORY.en.md`)**](docs/STORY.en.md) or on the [blog (English)](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series-en/).

## Key Capabilities (`v0.4.0`)

- **Cumulative Counters (`counter_agg` / `rollup`, `float8` and exact 64-bit `bigint`/`int4` overloads)**:
  - Out-of-order sorting, `reset` vs `ignore` drop policies, meter-swap `epoch` tracking, explicit `rollover_max` / `rollover_step` / `rollover_near_max` / `rollover_near_zero` wraparound detection.
  - Exact 64-bit/32-bit integer counter state (`icounter_state`) using internal `i128` arithmetic returning `numeric` — no `float8` precision loss above $2^{53}$.
  - Safe `rollup` of persisted states: rejects overlapping or non-adjacent ranges by default, or explicitly accepts `'skip_identical'`, `'skip'`, or `'bridge'` (preventing non-adjacent Time-of-Use peak inflation).
- **Bucketed Usage & Demand (`counter_series_agg` / `bucket_usage` / `bucket_usage_ranges` / `bucket_demand`)**:
  - Nominal grid snapping (`snap` / `snap_tolerance`), gap strategies (`on_gap => 'interpolate' | 'null'`), `unknown_seconds`, `rollover_count`, and prioritized `status` (`no_data > epoch_change > gap > partial > ok`).
- **Continuous Signals, Integration & Threshold Exposure (`series_agg` / `integral` / `time_weighted_avg` / `bucket_integral` / `time_in_range` / `bucket_time_in_range`)**:
  - Trapezoidal (`linear`, with exact threshold crossing interpolation) and step (`locf`) semantics, custom output units (e.g., Watts with `'1 hour'` directly yields Wh), and honest `max_gap` skipping during outages.
- **Discrete State Durations & Gaps-and-Islands (`state_agg` / `state_duration` / `bucket_state_duration` / `state_episodes`)**:
  - Track how long hosts or equipment stayed `UP` / `DEGRADED` / `DOWN` (or `ON` / `OFF`), merge consecutive runs into episodes, and honestly attribute missing heartbeats (`dt > max_gap`) to `is_unknown = true`.
- **In-Database ASOF Lookup & Resampling (`value_at` / `values_at` / `state_at` / `resample`)**:
  - Single-point and batch array ASOF queries supporting both `locf` and `linear` interpolation, never extrapolating before the first point, and enforcing `max_gap` staleness guards.
- **Trend Forecasting, Visual Downsampling & Bucket Stats (`linear_trend` / `predict_at` / `lttb` / `bucket_ohlc` / `time_weighted_stats`)**:
  - OLS linear regression anchored at `origin_ts` (avoiding epoch-microsecond overflow), Largest-Triangle-Three-Buckets (`lttb`) peak-preserving downsampling, per-bucket OHLC, and exact continuous time-weighted standard deviation.
- **Zero-Unnest Array Entrypoints (`series_from_arrays` / `state_from_arrays` / `counter_from_arrays`)**:
  - Operate directly on array-packed `(ts[], val[])` tables without `unnest()`.
- **Timezone & DST Bucketing, Data Quality & Debugging (`time_bucket` / `time_bucket_range` / `quality_agg` / `explain`)**:
  - Wall-clock day/month bucketing across DST transitions (23h/25h days in e.g. `Europe/Berlin`) with Rust cross-check `time_bucket_rs`; gap/spike/negative-delta anomaly detection; fixed-UTC `jsonb` state inspection via `explain()`.

## Quick Start

```sql
CREATE EXTENSION yunbao;
SELECT yunbao.yunbao_version();  -- 0.4.0
```

### 1. Cumulative Counter (32-bit Wraparound + Out-of-Order Packets)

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

### 2. Continuous Power Integration (Honest Outage Skipping, W → Wh)

```sql
SELECT yunbao.integral(s, 'linear', '45 minutes', '1 hour') AS wh,
       yunbao.time_weighted_avg(s, 'linear', '45 minutes')  AS avg_watts
FROM (
  SELECT yunbao.series_agg(ts, watts) AS s
  FROM (VALUES
    ('2026-12-17 00:00+08'::timestamptz, 100::float8),
    ('2026-12-17 00:30+08', 200),
    ('2026-12-17 01:00+08', 200),
    -- 01:00..03:00 outage (2h > 45m max_gap -> skipped honestly)
    ('2026-12-17 03:00+08',  50),
    ('2026-12-17 03:30+08',  50),
    ('2026-12-17 04:00+08',  50)
  ) v(ts, watts)
) q;
-- wh = 225, avg_watts = 112.5
```

### 3. In-Database ASOF Lookup with `max_gap` Staleness Guard

```sql
WITH s AS (
  SELECT yunbao.series_agg(ts, temp_c) AS st
  FROM (VALUES
    ('2026-12-17 10:00+08'::timestamptz, 22.0::float8),
    ('2026-12-17 10:05+08',              25.0),
    ('2026-12-17 10:35+08',              31.0)  -- 30-min sensor outage
  ) v(ts, temp_c)
)
SELECT yunbao.value_at(st, '2026-12-17 10:02:30+08', 'linear', '10 minutes') AS normal_point, -- 23.5
       yunbao.value_at(st, '2026-12-17 10:20:00+08', 'linear', '10 minutes') AS outage_point  -- NULL
FROM s;
```

## Documentation & Scenarios

| Document | English | 繁體中文 |
| --- | --- | --- |
| User Manual (`v0.4.0`) | [`docs/MANUAL.en.md`](docs/MANUAL.en.md) | [`docs/MANUAL.md`](docs/MANUAL.md) |
| Real-World Scenarios (`S01`–`S21`) | [`docs/SCENARIOS.en.md`](docs/SCENARIOS.en.md) | [`docs/SCENARIOS.md`](docs/SCENARIOS.md) |
| Changelog | [`CHANGES.md`](CHANGES.md) | [`CHANGES.md`](CHANGES.md) |
| Contributors | [`CONTRIBUTORS.md`](CONTRIBUTORS.md) | [`CONTRIBUTORS.md`](CONTRIBUTORS.md) |

## Verification

- **21 Self-Contained SQL Scenarios (`S01`–`S21`)**: [`scenarios/examples/`](scenarios/examples/)
  ```bash
  ./scenarios/examples/run_all.sh <your_database>
  ```
- **Dual-Engine Differential Oracles**:
  - **Python 3.12 + NumPy** ([`scenarios/oracle_compare.py`](scenarios/oracle_compare.py)): 51/51 (100%) public `yunbao` functions audited against `pg_proc` and cross-checked with randomized out-of-order inputs (`tol <= 1e-8`, exact `= 0` for `bigint`).
  - **R 4.6.2** ([`scenarios/oracle_compare.R`](scenarios/oracle_compare.R)): independent verification against R `lm()`, `approx()`, `rle()`, `diff()`, continuous integrals/stddev, and `POSIXct` `Europe/Berlin` DST transitions.
- **Upgrade Verification**: Clean `0.3.0 → 0.4.0` upgrade script (`sql/yunbao--0.3.0--0.4.0.sql`) verified with 0-line `pg_proc` catalog diff against fresh `0.4.0` install.

## Blog & Tutorials

- [Introduction (English): Meet yunbao — Why We Built a Nimble, Honest Time-Series Extension for PostgreSQL 19](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series-en/) ([繁體中文版](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series/))
- [Part 1: Smart Meter & Time-of-Use Pitfalls (Snap, 4.6x Peak Inflation, Meter Swap, Outage Demand)](https://bunko666-cloud.github.io/posts/yunbao01-pg19-smart-meter-tou/)
- [Part 2: No Native ASOF JOIN in PostgreSQL? Irregular Sampling, Linear Interpolation & `max_gap`](https://bunko666-cloud.github.io/posts/yunbao02-pg19-asof-join-resample/)
- [Part 3: Cold-Chain Warehouses & Host SLO (`time_in_range`, `state_duration`, `state_episodes`)](https://bunko666-cloud.github.io/posts/yunbao03-pg19-cold-chain-host-slo/)
- [Part 4: 64-bit NIC Counters, 32-bit Wraparound & `pg_stat_database` Precision Above $2^{53}$](https://bunko666-cloud.github.io/posts/yunbao04-pg19-64bit-counter-pg-stat/)
- [Part 5: Capacity Forecasting & Dashboards (`linear_trend`, `predict_at`, `lttb`, `bucket_ohlc`, `time_weighted_stats`)](https://bunko666-cloud.github.io/posts/yunbao05-pg19-capacity-forecast-lttb-ohlc/)
- [Part 6: Multi-Region DST (23h/25h Days), Batch Replay Dedup & Array-Packed Tables](https://bunko666-cloud.github.io/posts/yunbao06-pg19-dst-dedup-array-packed/)
- [Bonus: Rewriting Cold-Chain Fleet ASOF JOIN with yunbao (Semantic Comparison vs LATERAL & DuckDB)](https://bunko666-cloud.github.io/posts/yunbao-pg19-asof-join-cold-chain-rewrite/)

## Contributors

Designed, implemented, and verified collaboratively by human and AI contributors (see [`CONTRIBUTORS.md`](CONTRIBUTORS.md)):

- **kanazawa bunko（張友謙）** ([@bunko666-cloud](https://github.com/bunko666-cloud))
- **Grok Bot（RustBoy）**

## License

Licensed under the [PostgreSQL License](LICENSE).
