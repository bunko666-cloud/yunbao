# yunbao Real-World Scenarios (`S01`–`S21`)

<p><strong>English</strong> | <a href="SCENARIOS.md">繁體中文</a></p>

All 21 executable SQL scenarios live in [`scenarios/examples/`](../scenarios/examples/) and can be run end-to-end against any PostgreSQL 19 database with `yunbao 0.4.0` installed:

```bash
./scenarios/examples/run_all.sh <your_database>
```

| ID | Scenario | Key `yunbao` Features |
| --- | --- | --- |
| `S01` | Smart meter clock jitter (±seconds) | `counter_series_agg` with `snap` & `snap_tolerance`, `bucket_usage` |
| `S02` | Batch ETL replay deduplication | `rollup(..., 'skip_identical', ...)` |
| `S03` | Time-of-Use (TOU) tariff billing | `bucket_usage_ranges`, per-tariff `counter_agg` with `bucket_range` |
| `S04` | Non-adjacent peak rollup trap | `rollup(..., 'skip')` vs `'bridge'` (preventing off-peak inflation) |
| `S05` | Telemetry outage & anomaly QA | `quality_agg` (gaps, spikes, dips, negative deltas) |
| `S06` | Field meter replacement | `epoch` tracking, `unknown_seconds`, `status = 'epoch_change'` |
| `S07` | Contract demand during outages | `bucket_usage` / `bucket_demand` with `on_gap => 'interpolate'` vs `'null'` |
| `S08` | Multi-region DST (23h / 25h days) | `time_bucket` & `time_bucket_rs` in `Europe/Berlin` |
| `S09` | State inspection & debugging | `explain()` fixed-UTC `jsonb` output |
| `S10` | Smart lamp cumulative + instantaneous power | `counter_agg` + `series_agg` / `integral(..., '1 hour')` dual check |
| `S11` | 32-bit NIC counter wraparound | `rollover_max = 4294967295`, `rollover_count` vs `drops` |
| `S12` | PostgreSQL `pg_stat_database` restart monitoring | `counter_agg` `'reset'` policy, `rate` (TPS), cache hit ratio |
| `S13` | Cold-chain warehouse > 8°C compliance | `time_in_range`, `bucket_time_in_range` (`linear` vs `locf`) |
| `S14` | Host SLO availability with probe outages | `state_agg`, `state_duration`, `bucket_state_duration` (`is_unknown = true`) |
| `S15` | 64-bit counters above $2^{53}$ | `counter_agg(timestamptz, bigint)` (`icounter_state`, exact `i128` `numeric`) |
| `S16` | Array-packed tables without `unnest()` | `series_from_arrays`, `state_from_arrays`, `counter_from_arrays` |
| `S17` | In-database ASOF lookup & staleness guard | `value_at`, `values_at`, `state_at` with `max_gap` |
| `S18` | Disk capacity linear trend & forecasting | `linear_trend(..., '1 day')`, `predict_at` |
| `S19` | Dashboard peak-preserving downsampling | `lttb` vs naive stride sampling |
| `S20` | Host incident episodes (gaps-and-islands) | `state_episodes` with honest `is_unknown = true` segments |
| `S21` | Bucket OHLC & continuous time-weighted stats | `bucket_ohlc`, `time_weighted_stats` (`twa`, `stddev`) |
