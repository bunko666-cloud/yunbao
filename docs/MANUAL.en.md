# yunbao (雲豹) User Manual (`v0.4.0`)

<p><strong>English</strong> | <a href="MANUAL.md">繁體中文</a></p>

> Target PostgreSQL version: **PostgreSQL 19** (`yunbao 0.4.0`, verified on Rocky Linux 10.3 x86_64 + PostgreSQL 19.0).
> All functions live in schema `yunbao`.

```sql
CREATE EXTENSION yunbao;
SELECT yunbao.yunbao_version();  -- 0.4.0
```

## 1. Core State Types

| Type | Produced By | Stores | Best For |
| --- | --- | --- | --- |
| `yunbao.counter_state` | `counter_agg(ts, float8, ...)` | Fixed-size summary (endpoints, delta, drops, epochs, rollovers, optional `bucket_range`) | Persisting hourly/daily summaries and safely merging with `rollup()` |
| `yunbao.icounter_state` | `counter_agg(ts, bigint\|int4, ...)` | Fixed-size exact 64-bit integer summary (`i128` delta → `numeric`) | High-volume 64-bit NIC/DB counters above $2^{53}$ without `float8` rounding |
| `yunbao.counter_series_state` | `counter_series_agg(...)` / `counter_from_arrays(...)` | Full ordered reading series | Bucketed usage (`bucket_usage`), demand (`bucket_demand`), grid snapping |
| `yunbao.series_state` | `series_agg(...)` / `series_from_arrays(...)` | Full ordered `(ts, float8)` signal | Integration (`integral`), `time_in_range`, ASOF (`value_at`/`values_at`), `resample`, `linear_trend`, `lttb`, `bucket_ohlc`, `time_weighted_stats` |
| `yunbao.state_state` | `state_agg(...)` / `state_from_arrays(...)` | Full ordered discrete text states | `state_duration`, `bucket_state_duration`, `state_episodes`, `state_at` |
| `yunbao.quality_state` | `quality_agg(...)` | Anomaly counters (gaps, spikes, dips, negative deltas) | Telemetry QA before billing or analytics |

All aggregates sort by timestamp internally (input order does not affect results), ignore rows with `NULL` timestamp or value, and reject `NaN` / `Infinity`.

---

## 2. Cumulative Counters (`counter_agg`, `reset`/`ignore`, `epoch`, `rollover`)

```sql
yunbao.counter_agg(ts, value [, policy [, epoch [, bucket_range [, rollover_max [, rollover_step [, rollover_near_max [, rollover_near_zero]]]]]]])
```

- **`policy`**:
  - `'reset'` (default): treats a drop as a counter reset to zero and adds the new reading; rejects negative readings.
  - `'ignore'`: skips the drop step and resets the baseline to the new reading.
  - Both increment `drops(cs)`.
- **`epoch`**: device/meter generation ID (`bigint`). When `epoch` changes between consecutive points, that transition contributes **0** usage and increments `epoch_changes(cs)` (preventing fabricated usage across a meter swap).
- **`rollover_*`**: when `rollover_max` is set, both `rollover_near_max` and `rollover_near_zero` are required. A drop within the same `epoch` where `prev >= rollover_max - rollover_near_max` and `curr <= rollover_near_zero` is recognized as wraparound:
  $$\Delta = (\text{rollover\_max} - \text{prev}) + \text{rollover\_step} + \text{curr}$$
  and increments `rollover_count(cs)` instead of `drops(cs)`. If an `epoch` change and a drop occur together, `epoch` change wins.
- **Exact Integer Overload (`icounter_state`)**: passing `bigint` or `int4` produces `yunbao.icounter_state`. `yunbao.delta(ics)` returns exact `numeric` computed in 128-bit integer arithmetic (`i128`), avoiding `float8` loss above $2^{53} = 9{,}007{,}199{,}254{,}740{,}992$.

**Accessors**: `delta`, `rate`, `drops`, `epoch_changes`, `rollover_count`, `skipped_gaps`, `num_points`, `first_time`, `last_time`, `first_val`, `last_val`, `counter_policy`, `bucket_range`, `explain`.

---

## 3. Safe Rollup (`rollup`)

```sql
yunbao.rollup(state [, on_overlap [, gap]])
```

- **`on_overlap`**: `'error'` (default) rejects overlapping ranges; `'skip_identical'` deduplicates identical batch-replayed ranges.
- **`gap`** (active when `bucket_range` is recorded on `counter_agg`):
  - `'error'` (default): refuses non-adjacent states.
  - `'skip'`: skips gaps between non-adjacent windows (essential for Time-of-Use peak-only rollups so off-peak usage is never bridged into peak totals) and counts them in `skipped_gaps(cs)`.
  - `'bridge'`: bridges across gaps (only appropriate when bridging outage gaps within a contiguous billing window).

---

## 4. Bucketed Usage, Demand & Grid Snapping

```sql
yunbao.counter_series_agg(ts, value [, policy [, epoch [, snap [, snap_tolerance [, rollover_max, rollover_step, rollover_near_max, rollover_near_zero]]]]])
yunbao.bucket_usage(s, start, stop, width [, max_gap [, on_gap]])
yunbao.bucket_usage_ranges(s, buckets tstzrange[] [, max_gap [, on_gap]])
yunbao.bucket_demand(s, start, stop, width [, max_gap [, on_gap]])
```

- **`snap` / `snap_tolerance`**: snaps slightly jittered readings (e.g., `08:14:52` with `snap => '15 minutes', snap_tolerance => '1 minute'`) onto exact grid boundaries; out-of-tolerance points are tracked via `snap_outliers()`.
- **`on_gap`**:
  - `'interpolate'` (default): distributes usage across gap buckets proportionally by time (conserving total billed usage).
  - `'null'`: leaves gap buckets `NULL` (ideal for peak demand auditing or charts where averaged flat lines would mask spikes).
- **`status` priority**: `no_data > epoch_change > gap > partial > ok`. `unknown_seconds` reports unobservable time (such as a meter swap window).

---

## 5. Continuous Signals: Integration, Threshold Time & Stats

```sql
yunbao.series_agg(ts, value)
yunbao.series_from_arrays(ts timestamptz[], vals float8[])

yunbao.integral(s [, method [, max_gap [, unit]]])
yunbao.time_weighted_avg(s [, method [, max_gap]])
yunbao.bucket_integral(s, start, stop, width [, method [, max_gap [, unit]]])
yunbao.time_in_range(s, low float8, high float8 [, method [, max_gap [, unit]]])
yunbao.bucket_time_in_range(s, start, stop, width, low, high [, method [, max_gap [, unit]]])
yunbao.bucket_ohlc(s, start, stop, width)
yunbao.time_weighted_stats(s [, method [, max_gap]])
```

- `method`: `'linear'` (trapezoidal, exact linear crossing for `time_in_range`) or `'locf'` (step function).
- Any segment with `dt > max_gap` is honestly skipped rather than interpolated across an outage.
- `bucket_ohlc` outputs `(bucket_start, bucket_end, open, high, low, close, readings, status)` with `status = 'empty'` on empty buckets.
- `time_weighted_stats` returns exact continuous-time `(twa, stddev, min_val, max_val, open_val, close_val, covered_seconds, gap_seconds, readings)`.

---

## 6. Discrete State Durations & Gaps-and-Islands

```sql
yunbao.state_agg(ts, state text)
yunbao.state_from_arrays(ts timestamptz[], states text[])

yunbao.state_duration(s [, max_gap [, unit]])
yunbao.bucket_state_duration(s, start, stop, width [, max_gap [, unit]])
yunbao.state_episodes(s [, max_gap [, unit]])
```

- Consecutive identical states are merged into episodes (`state_episodes`).
- Whenever `dt > max_gap`, that interval is emitted with `state = NULL, is_unknown = true`, guaranteeing honest SLO accounting where probe outages are never miscounted as uptime or downtime.

---

## 7. In-Database ASOF Lookup & Resampling

```sql
yunbao.value_at(s series_state, target_ts timestamptz [, method [, max_gap]]) -> float8
yunbao.values_at(s series_state, target_ts timestamptz[] [, method [, max_gap]]) -> TABLE(ts, val)
yunbao.state_at(s state_state, target_ts timestamptz [, max_gap]) -> text
yunbao.resample(s series_state, start, stop, step [, method [, max_gap]]) -> TABLE(ts, value)
```

- Never extrapolates before the first observation (returns `NULL`).
- After the last observation: `'linear'` returns `NULL`; `'locf'` carries forward the last value unless `target_ts - last_ts > max_gap`.
- For batch ASOF joins in PostgreSQL, aggregate target timestamps per entity with `array_agg()` and pass once to `values_at()`.

---

## 8. Linear Trend, Capacity Forecasting & LTTB Downsampling

```sql
yunbao.linear_trend(s series_state [, unit]) -> TABLE(slope, intercept, r2, n, origin_ts)
yunbao.predict_at(s series_state, target_ts timestamptz) -> float8
yunbao.lttb(s series_state, target_points int4) -> TABLE(ts, val)
```

- `linear_trend` anchors `x = 0` at `origin_ts` (the first sample) for numerical stability; e.g., `unit => '1 day'` directly gives GB/day growth rate.
- `lttb` implements Largest-Triangle-Three-Buckets (`target_points >= 2`), preserving first/last points and visual peaks/valleys for dashboard charts.

---

## 9. Timezone/DST Bucketing, Quality & Debugging

- **`yunbao.time_bucket(width, ts [, tz [, origin]])`** & **`yunbao.time_bucket_range(...)`**: wall-clock alignment for day/month intervals (accurately handling 23-hour spring-forward and 25-hour fall-back days in DST zones like `Europe/Berlin`), absolute alignment for sub-day widths. Includes Rust cross-verification function `time_bucket_rs`.
- **`yunbao.quality_agg(ts, val, expected_step, max_gap, spike_threshold [, spike_mode])`**: detects gaps, negative deltas, single-point spikes (`'delta'` or `'rate'`), and dips.
- **`yunbao.explain(state)`**: returns a fixed-UTC `jsonb` diagnostic snapshot for any yunbao state type.
