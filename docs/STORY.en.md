> **English** | [繁體中文](STORY.md) | [README](../README.md) · [Blog Edition](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series-en/)

# Meet yunbao (雲豹): The Story Behind the Name and the Extension

## Why "yunbao" (雲豹)?

In Mandarin, **Yúnbào (雲豹)** means **Clouded Leopard**. The name honors the **Formosan Clouded Leopard** (*Neofelis nebulosa brachyura*), a legendary native wild cat of Taiwan's mountain forests, renowned for its **agility, balance, and precision** across steep, uneven terrain.

Real-world time-series data is never a smooth highway — it is a jagged mountain jungle of late meter readings, hardware swaps, counter rollovers, sensor outages, out-of-order packets, and daylight saving transitions. `yunbao` is built to move swiftly, lightly, and accurately through that terrain right inside PostgreSQL 19.

## Why We Built It

Teams working with smart meters, cold-chain fleets, factory sensors, or infrastructure monitoring often start with simple SQL, only to watch production edge cases scatter fragile workarounds across Python services, BI tools, or a second specialized database.

`yunbao` asks a simpler question: **if you already trust PostgreSQL 19, can a lightweight Rust (`pgrx`) extension give PostgreSQL the physical common sense of time-series data without forcing you to abandon your schema or ecosystem?**

## Five Everyday Problems It Quietly Solves

1. **Utility & counter billing**: snaps jittery readings to grid boundaries, tracks meter replacements via epochs, and avoids blending off-peak hours into non-contiguous peak rollups.
2. **ASOF alignment**: matches orders, deliveries, or trades to the latest sensor or market reading — with `max_gap` protection so stale data is never silently treated as fresh.
3. **State durations & SLOs**: converts discrete status pings into exact durations, availability ratios, and episode intervals.
4. **Forecasting & crisp dashboards**: built-in linear trend forecasting, OHLC summaries, and LTTB visual downsampling directly in SQL.
5. **Unglamorous operational edges**: 23-hour/25-hour DST days, duplicate replay deduplication, and compact array-packed history tables.

## Core Principle: Honesty Over Cosmetic Charts

Instead of silently filling missing intervals with `0` or smoothing over hardware swaps, `yunbao` computes what is known with precision and explicitly reports what is unknown (`unknown_seconds`, `gap`, `epoch_change`) — leaving business judgment in human hands.

## Built Together

`yunbao` was crafted through human + AI collaboration between **kanazawa bunko** and **Grok Bot (RustBoy)** — documented openly in [`CONTRIBUTORS.md`](../CONTRIBUTORS.md).

## Explore Further

- [README (English)](../README.md) · [README (繁體中文)](../README.zh-TW.md)
- [Full Reference Manual (English)](MANUAL.en.md) · [使用手冊（繁體中文）](MANUAL.md)
- [21 Production Scenarios (English)](SCENARIOS.en.md) · [21 個實戰場景（繁體中文）](SCENARIOS.md)
- [Blog: Meet yunbao (English)](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series-en/) · [部落格：認識雲豹（繁體中文）](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series/)
