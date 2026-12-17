# 雲豹 yunbao 使用手冊（`v0.4.0`）

<p><a href="MANUAL.en.md">English</a> | <strong>繁體中文</strong></p>

> 草稿，2026-12-17 臺北。對象是第一次使用雲豹的人。
> 環境：PostgreSQL 19.0。雲豹 0.4.0 目前支援 PostgreSQL 19。
> 範例數字來自 2026-12-17 在 PostgreSQL 19.0 上實際執行的結果。

## 1. 雲豹做什麼

雲豹是給累計讀數用的 PostgreSQL 擴充。電表、水表、流量計這類儀器回報的是「到目前為止的累計值」，不是這一段用了多少。雲豹把一串累計讀數收成一個狀態，再算出這段時間的用量、下降次數、換表次數，以及每個時間桶的用量。

三個狀態型別：

| 型別 | 由誰產生 | 保存什麼 | 適合 |
|---|---|---|---|
| `yunbao.counter_state` | `counter_agg` | 頭尾、用量、下降、換表、歸零次數。大小固定 | 存進日狀態表，之後用 `rollup` 接起來 |
| `yunbao.counter_series_state` | `counter_series_agg` | 整串讀數 | 再切成時間桶：`bucket_usage`、`bucket_demand` |
| `yunbao.series_state` | `series_agg` | 整串讀數 | 固定格點重取樣 `resample`、時間積分 `integral` / `bucket_integral`、時間加權平均 `time_weighted_avg` |

函式都在 schema `yunbao`。安裝後：

```sql
CREATE EXTENSION yunbao;
SELECT yunbao.yunbao_version();  -- 0.4.0
```

## 2. 第一個例子：一段累計讀數用了多少

```sql
CREATE TEMP TABLE meter_reading (ts timestamptz, kwh float8);
INSERT INTO meter_reading VALUES
 ('2026-12-01 00:00+08', 100),
 ('2026-12-01 01:00+08', 103),
 ('2026-12-01 02:00+08', 107);

SELECT yunbao.delta(yunbao.counter_agg(ts, kwh)) AS delta,
       yunbao.drops(yunbao.counter_agg(ts, kwh)) AS drops
FROM meter_reading;
```

結果：`delta` 7，`drops` 0。100 到 107，用了 7。

`counter_agg` 會先依時間排序再計算，所以輸入順序不影響結果。時間或讀數是 NULL 的列會略過。NaN、無限大的讀數，以及無限大的時間，會直接報錯。

## 3. 讀數下降時：reset 與 ignore

累計讀數變小，常見原因是表歸零重來、換表，或讀數壞掉。`policy` 決定怎麼算這一步。

```sql
SELECT yunbao.delta(yunbao.counter_agg(ts, kwh, 'reset'))  AS reset_delta,
       yunbao.delta(yunbao.counter_agg(ts, kwh, 'ignore')) AS ignore_delta,
       yunbao.drops(yunbao.counter_agg(ts, kwh, 'reset'))  AS drops
FROM (VALUES
  ('2026-12-01 00:00+08'::timestamptz, 10::float8),
  ('2026-12-01 01:00+08', 14),
  ('2026-12-01 02:00+08', 3),
  ('2026-12-01 03:00+08', 5)
) v(ts, kwh);
```

結果：`reset_delta` 9，`ignore_delta` 6，`drops` 1。

- `reset`（預設）：下降視為歸零重來，把新讀數加進用量。10→14 加 4，14→3 加 3，3→5 加 2，合計 9。
- `ignore`：下降這一步不加用量，只把基準移到新讀數。10→14 加 4，14→3 不加，3→5 加 2，合計 6。
- 兩種政策都會把這次下降計入 `drops`。
- `reset` 不接受負的讀數。

同一組資料裡的 `policy` 必須相同，否則報錯。

## 4. 換表：epoch

第 4 個參數 `epoch` 是表號或段號。`epoch` 改變的那一步不計用量，因為舊表最後一筆和新表第一筆之間實際用了多少，無法從讀數得知。這一步計入 `epoch_changes`。

```sql
yunbao.counter_agg(ts, value, policy, epoch)
```

NULL 的 `epoch` 彼此視為同一個值。

## 5. 儀表轉回 0：rollover

五位數電表到 99999 之後回到 0，這是正常歸零，不是讀數壞掉。開啟 rollover 時，由呼叫者給四個參數：

| 參數 | 意義 |
|---|---|
| `rollover_max` | 儀表的最大讀數。五位數表是 99999 |
| `rollover_step` | 從最大讀數回到 0 時跨過的那一步，預設 1。模數是 `rollover_max + rollover_step` |
| `rollover_near_max` | 前一筆距離上限多近，才算「接近上限」 |
| `rollover_near_zero` | 後一筆距離 0 多近，才算「接近 0」 |

開啟 `rollover_max` 時，`rollover_near_max` 和 `rollover_near_zero` 必填。雲豹不替計費決定這個距離。

判定：同一個 `epoch`，後一筆小於前一筆，前一筆 `>= rollover_max - rollover_near_max`，而且後一筆 `<= rollover_near_zero`。用量是 `(rollover_max - 前一筆) + rollover_step + 後一筆`。不符合這兩個距離的下降，仍照第 3 節的政策處理。換表和歸零同時發生時，以換表為準，這一步不計用量，也不計歸零。

```sql
SELECT yunbao.delta(yunbao.counter_agg(ts, kwh, 'reset', NULL, NULL, 99999, 1, 100, 100)) AS delta,
       yunbao.rollover_count(yunbao.counter_agg(ts, kwh, 'reset', NULL, NULL, 99999, 1, 100, 100)) AS rollover_count,
       yunbao.drops(yunbao.counter_agg(ts, kwh, 'reset', NULL, NULL, 99999, 1, 100, 100)) AS drops
FROM (VALUES
  ('2026-12-01 00:00+08'::timestamptz, 99990::float8),
  ('2026-12-01 01:00+08', 99995),
  ('2026-12-01 02:00+08', 3),
  ('2026-12-01 03:00+08', 10)
) v(ts, kwh);
```

結果：`delta` 20，`rollover_count` 1，`drops` 0。99995 到 3 被認成歸零：(99999 − 99995) + 1 + 3 = 8，再加上前面的 5 和後面的 7。

同一串資料若不開 rollover，`delta` 15，`rollover_count` 0，`drops` 1。99995 到 3 被當成 reset，只加了新讀數 3。

`counter_series_agg` 也有同樣的 rollover 參數。`bucket_usage` 的結果多一欄 `rollover_count`。

## 6. 從狀態取出數字

| 函式 | 意義 |
|---|---|
| `delta(cs)` | 這段狀態算出的用量 |
| `rate(cs)` | 每秒用量。只有一點，或時間跨度為 0，回 NULL |
| `drops(cs)` | 讀數下降的次數 |
| `epoch_changes(cs)` | 換表次數 |
| `rollover_count(cs)` | 認成儀表歸零的次數 |
| `skipped_gaps(cs)` | `rollup` 用 `'skip'` 跳過的缺口次數 |
| `num_points(cs)` | 點數 |
| `first_time(cs)`、`last_time(cs)` | 第一筆、最後一筆的時間 |
| `first_val(cs)`、`last_val(cs)` | 第一筆、最後一筆的讀數 |
| `counter_policy(cs)` | 使用的政策 |
| `bucket_range(cs)` | 這個狀態所屬的桶範圍 |

## 7. 把每天的狀態接起來：rollup

`counter_state` 可以存表。之後用 `rollup` 把多天接成一段。

```sql
yunbao.rollup(counter_state)
yunbao.rollup(counter_state, on_overlap, gap)
```

聚合不能用具名參數，所以第二、第三個參數用位置傳。不改的那個位置傳 NULL，例如 `rollup(cs, NULL, 'skip')`、`rollup(cs, 'skip_identical', NULL)`。

**重疊。** 預設遇到重疊就報錯，訊息會指出兩段範圍。精簡狀態只記頭尾，無法判斷部分重疊裡哪些點重複，所以不會猜。批次重跑造成兩段完全相同時，可以用 `on_overlap => 'skip_identical'` 只算一次。需要處理任意重疊時，改存 `counter_series_agg`，再用 `bucket_usage`。

**不相鄰。** 只有 `counter_agg` 的第 5 個參數帶了桶範圍 `tstzrange`（`'[)'`）時，`rollup` 才判斷兩段是否相鄰。

- 離線造成的空隙，應該把前後接起來。
- 自己濾掉某些時段，例如只留尖峰時段，就不能把時段之間的用電算進去。

`gap` 三種模式：

| 值 | 行為 |
|---|---|
| `'error'`（預設） | 不相鄰就報錯 |
| `'bridge'` | 把缺口內的用量算進去，也就是舊行為 |
| `'skip'` | 不算缺口內的用量，`skipped_gaps` 記次數 |

分時段計費時，每個時段實例做一個帶桶範圍的狀態，再 `rollup(cs, NULL, 'skip')`，才是只算本時段。不帶桶範圍的舊寫法，會把時段之間的用電也算進去。

## 8. 切成時間桶：bucket_usage

`counter_series_agg` 保留整串讀數，再交給 `bucket_usage` 或 `bucket_demand`。

```sql
yunbao.counter_series_agg(ts, value, policy, epoch, snap, snap_tolerance)
yunbao.bucket_usage(s, start, stop, width, max_gap, on_gap)
yunbao.bucket_usage(s, buckets tstzrange[], max_gap)
yunbao.bucket_usage_ranges(s, buckets tstzrange[], max_gap, on_gap)
yunbao.bucket_demand(s, start, stop, width, max_gap, on_gap)
```

範圍清單若要選 `on_gap`，用 `bucket_usage_ranges`。`bucket_usage(s, buckets, max_gap)` 維持固定的 `'interpolate'`。原因是未加型別的文字常數在多載之間無法唯一決定。

`bucket_usage` 的欄位：`bucket_start`、`bucket_end`、`usage`、`readings`、`max_span_seconds`、`unknown_seconds`、`rollover_count`、`status`。範圍清單的版本另外有 `idx`。`bucket_demand` 的欄位是 `bucket_start`、`bucket_end`、`demand`、`status`。

**status** 的優先順序是 `no_data` > `epoch_change` > `gap` > `partial` > `ok`。換表那一步不計用量。`unknown_seconds` 是桶裡換表那一步的秒數。`epoch_change` 的桶，`usage` 只算得出來的部分，不是 NULL。

**大缺口的兩種模式：**

| `on_gap` | 行為 | 適合 |
|---|---|---|
| `'interpolate'`（預設） | 缺口兩端之間按時間比例分配，各桶加總等於總用量 | 計費、對帳 |
| `'null'` | 跨過大缺口的桶留 NULL，不把猜的值當成讀數。加總不再等於總用量 | 畫圖、分析 |

只看完整的桶時，可以用 `WHERE status = 'ok'`。

## 9. 抄表時間不整齊：snap

讀數的值屬於名目時間，例如 10:15，但收到的時間戳可能是 10:14:58 或 10:15:12。直接用實際時間戳內插，邊界上的用量會錯置。`date_bin` 往下取整，會把提早幾秒的 10:14:58 放到前一格 10:00。

```sql
yunbao.counter_series_agg(ts, kwh, 'reset', NULL, '15 minutes', '2 minutes')
```

`snap` 和 `snap_tolerance` 只能用位置參數。兩個都 NULL 表示不對齊。在容許範圍內的讀數對到最近的格點；超出容許範圍的維持原時間，並由 `snap_outliers(s)` 計數。同一個格點上讀數相同只留一筆，讀數不同則報錯。

## 10. 時間桶的切法：time_bucket

```sql
yunbao.time_bucket(width, ts, origin, tz)
yunbao.time_bucket_range(width, ts, origin, tz)
```

回傳這個時間所在桶的起點，或半開範圍 `'[)'`。

- 小時、分鐘這類純時間寬度，依絕對時間切，和 `date_bin` 相同。省略 `origin` 時會用到 `TimeZone`，所以是 STABLE。
- 日、月寬度依當地牆鐘切。
- 寬度不能把月和日、或月和時間混在一起。
- 主名稱 `time_bucket` 是 plpgsql，也是參考答案。`time_bucket_rs` 是語意相同的 Rust 版本，時區只問 PostgreSQL 自己的函式。

在 `Asia/Taipei`：

```sql
SELECT yunbao.time_bucket('1 hour', '2026-12-01 10:14:58+08') AS hour_bucket,
       yunbao.time_bucket('1 day',  '2026-12-01 10:14:58+08') AS day_bucket;
```

結果：`2026-12-01 10:00:00+08`、`2026-12-01 00:00:00+08`。

有日光節約時間的地區，秋天重複的那一小時是兩個桶，春天少一個桶。若要讓小時桶跟著牆鐘，先 `ts AT TIME ZONE 'Europe/Berlin'` 再切。`yunbao.yb_tz_transitions(tz, from, to)` 可以看一段時間裡的時區轉換。

## 11. 重取樣與資料品質

```sql
yunbao.series_agg(ts, value)
yunbao.resample(s, start, stop, step, method, max_stale)
```

格點是 `start + k * step`，範圍 `[start, stop)`。`method` 是 `'locf'` 或 `'linear'`。超過 `max_stale` 的格點回 NULL。`linear` 不外插。

```sql
yunbao.quality_agg(ts, value, max_gap, spike_threshold, spike_mode)
```

回傳 jsonb，列出缺口、負差、突波、凹陷、重複與衝突。`spike_mode` 預設 `'delta'`，比較相鄰讀數的差；`'rate'` 的門檻單位是「值 ÷ 小時」，抄表間隔不固定時用它。這個聚合也只能用位置參數。品質檢查只找出問題，不修改讀數。

單點暴增在 `reset` 和 `ignore` 下都會多算。單點變成 0，在 `reset` 下會多算接近一整個累計值。先用 `quality_agg` 找出來，再決定是否剔除。

## 11b. 不累計數值的時間積分與時間加權平均（0.4.0）

有些設備回報的不是累計值，而是當下的瞬時功率（W）、流量或開關調光狀態。這類資料直接用 `series_agg(ts, value)` 收進 `series_state`（一樣會依時間排序並處理無線亂序到達），再做時間積分或時間加權平均：

```sql
yunbao.integral(s, method := 'linear', max_gap := NULL, unit := '1 second')
yunbao.time_weighted_avg(s, method := 'linear', max_gap := NULL)
yunbao.bucket_integral(s, start, stop, width, method := 'linear', max_gap := NULL, unit := '1 second')
```

- `method`：`'linear'`（預設，梯形積分，適合功率、流量這類連續訊號）或 `'locf'`（左端點階梯積分，適合開關、調光段位這類維持狀態直到下次改變的訊號）。
- `unit`：積分時間單位，預設 `'1 second'`。瞬時功率（W）配 `'1 hour'` 可直接算出 Wh。
- `max_gap`：相鄰兩點間隔超過 `max_gap` 視為斷電或斷線空窗，該段跳過不積分，不把斷電數小時誤算成持續耗電。`time_weighted_avg` 的分母只算有效覆蓋時間。
- `bucket_integral` 回傳 `bucket_start`、`bucket_end`、`integral`、`covered_seconds`、`gap_seconds`、`readings`、`status`（優先順序：`no_data` > `gap` > `partial` > `ok`）。

實測（智慧燈具瞬時功率 W，無線亂序到達，01:00–03:00 外部斷電 2 小時，`max_gap => '45 minutes'`、`unit => '1 hour'`）：
- `linear` 總耗電 225 Wh、時間加權平均 112.5 W；`locf` 總耗電 200 Wh、平均 100 W。
- 每小時分桶：00:00–01:00 得 175 Wh（`ok`）、01:00–03:00 兩桶為 NULL（`gap_seconds` 各 3600、`no_data`）、03:00–04:00 得 50 Wh（`ok`）。

## 13b. 數值精度說明（float8 與 32-bit／64-bit 計數器）

目前讀數欄位使用 `double precision`（IEEE 754 float8），可精確表示所有 32-bit 整數計數器（例如網卡 32-bit 封包計數器 `rollover_max = 4294967295`、`rollover_step = 1`）。但 64-bit 整數超過 2^53（約 9×10^15）時會有浮點精度損失；整數型別的同名異式多載函式排在功能齊全之後開發。

## 12. 看懂一個狀態：explain

```sql
SELECT jsonb_pretty(yunbao.explain(yunbao.counter_agg(ts, kwh)))
FROM meter_reading;
```

`explain` 回傳 jsonb，時間固定用 UTC，並標示 `"timezone": "UTC"`。上面三筆讀數的結果裡，`first_ts` 是 `2026-11-30T16:00:00+00:00`，也就是臺北時間 2026-12-01 00:00，`delta` 是 7。

`explain` 只給人看，不能匯回成狀態。狀態本身的時間仍是內部的微秒整數。`counter_series_state` 會列出全部讀數；狀態很大時，用 `yunbao.explain(s) - 'points'` 只看摘要。

錯誤訊息的 HINT 是英文。

## 13. 版本

`counter_state` 目前寫入版本 3，讀取仍接受版本 1、版本 2。從 0.2.0 升到 0.3.0 使用升級腳本 `yunbao--0.2.0--0.3.0.sql`。不提供從 0.1 直接升級。改名不保留舊名稱的別名。

## 14. arg_max 與 arg_min

```sql
yunbao.arg_max(arg, val)
yunbao.arg_min(arg, val)
```

回傳 `val` 最大或最小那一列的 `arg`。`val` 相同時，取 `arg` 較小的那一列。`arg` 或 `val` 為 NULL 的列略過。

---

## 10. 門檻超標時數（`time_in_range` / `bucket_time_in_range`，`0.4.0`）

直接復用 `series_state`，精確計算不累計訊號落在指定門檻區間 `[lower, upper]` 內的持續時間：
- `yunbao.time_in_range(s, lower DEFAULT NULL, upper DEFAULT NULL, method DEFAULT 'linear', max_gap DEFAULT NULL, unit DEFAULT '1 second') -> float8`
- `yunbao.bucket_time_in_range(s, start, stop, width, lower DEFAULT NULL, upper DEFAULT NULL, method DEFAULT 'linear', max_gap DEFAULT NULL, unit DEFAULT '1 second')`
- 單邊門檻：`lower` 非 NULL、`upper` 為 NULL 表示 `v >= lower`；`lower` 為 NULL、`upper` 非 NULL 表示 `v <= upper`；兩者皆給表示 `lower <= v <= upper`。
- `linear` 模式以解析線性交點計算穿越時間（無重取樣格點誤差）；超過 `max_gap` 的斷線段誠實跳過並計入 `gap_seconds`。

---

## 11. 離散狀態持續時間（`state_agg` / `state_duration` / `bucket_state_duration`，`0.4.0`）

適用主機 `UP`/`DEGRADED`/`DOWN`、燈具 `ON`/`OFF`、產線稼動狀態等離散文字狀態：
- `yunbao.state_agg(ts timestamptz, state text) -> yunbao.state_state`（自動排序、同時間戳同值去重、同時間戳異值報錯）。
- `yunbao.state_duration(s, max_gap DEFAULT NULL, unit DEFAULT '1 second') -> TABLE(state, is_unknown, duration, pct, segments)`：超過 `max_gap` 的空窗歸入 `is_unknown = true`（`state IS NULL`），不誤算成維持原狀態。
- `yunbao.bucket_state_duration(s, start, stop, width, max_gap DEFAULT NULL, unit DEFAULT '1 second')`：逐桶切分並回報 `covered_seconds`、`unknown_seconds` 與 `status`。
- `yunbao.explain(state_state)`：輸出固定 UTC 的 `jsonb` 除錯檢視。

---

## 12. 64-bit / 32-bit 精確整數計數器多載（`icounter_state`，`0.4.0`）

- 傳入 `bigint` 或 `integer` 欄位給 `yunbao.counter_agg(ts, val, ...)` 時，自動分派至精確整數型別 `yunbao.icounter_state`（內部以 `i128` 累積，`yunbao.delta(icounter_state)` 回傳 `numeric`）。
- 即使計數器讀數超過 IEEE-754 `float8` 的安全整數上限 \(2^{53} = 9{,}007{,}199{,}254{,}740{,}992\)，仍能精確到個位數，涵蓋 Linux 64-bit 網卡流量與 PostgreSQL `pg_stat_*` 累計指標。
- 同步支援 `rollup(icounter_state, ...)`、`rollover` 與 `explain(icounter_state)`。

---

## 13. 陣列建構子（`*_from_arrays`，`0.4.0`）

當資料表為節省 tuple header 與索引空間，已先以 `array_agg()` 壓縮成並行陣列欄位 `(ts[], val[])` 儲存時，可免去 `unnest()` 展開與 `GROUP BY` 重聚，直接建構雲豹狀態：
- `yunbao.series_from_arrays(ts timestamptz[], val float8[]) -> series_state`
- `yunbao.state_from_arrays(ts timestamptz[], state text[]) -> state_state`
- `yunbao.counter_from_arrays(ts timestamptz[], val float8[] | bigint[] | integer[], policy DEFAULT 'reset') -> counter_state | icounter_state`
- 兩陣列長度不符會立即報錯並附英文 `HINT`；任一端為 `NULL` 的配對自動忽略；內部仍依時間排序並檢查衝突值。

---

## 14. 獨立數學對照（Python / NumPy Differential Oracle）

`scenarios/oracle_compare.py` 以獨立的 Python + NumPy（`numpy.trapezoid`）對照雲豹在亂序、大缺口與超過 \(2^{53}\) 64-bit 計數器上的計算結果：
```bash
python3 scenarios/oracle_compare.py <your_database>
```

---

## 0.4.0 新增查詢家族（ASOF、趨勢、LTTB、事件段、OHLC 與時間加權統計）

### 1. ASOF 時間對齊取值
- `yunbao.value_at(s series_state, at timestamptz, method text DEFAULT 'locf', max_gap interval DEFAULT NULL) -> float8`
- `yunbao.values_at(s series_state, ats timestamptz[], method text DEFAULT 'locf', max_gap interval DEFAULT NULL) -> TABLE(ts timestamptz, val float8)`
- `yunbao.state_at(s state_state, at timestamptz, max_gap interval DEFAULT NULL) -> text`

針對無原生 `ASOF JOIN` 的 PostgreSQL，直接在有序狀態上以 \(O(\log n)\) 二分搜尋取任意時間點的值或狀態，並內建 `locf`／`linear` 插值與 `max_gap` 斷訊保護（越界或超過 `max_gap` 誠實回傳 `NULL`）。

### 2. 線性趨勢斜率與預測（OLS）
- `yunbao.linear_trend(s series_state, unit interval DEFAULT '1 second') -> TABLE(slope float8, intercept float8, r2 float8, n bigint, origin_ts timestamptz)`
- `yunbao.predict_at(s series_state, target_ts timestamptz) -> float8`

以首點 `origin_ts` 為原點做最小平方法線性回歸，避免 epoch 微秒平方溢位；可直接指定 `unit => '1 day'` 得出「每天成長 GB 數」，並以 `predict_at` 外推未來容量。

### 3. 視覺極值保留降採樣（LTTB）
- `yunbao.lttb(s series_state, target_points int4) -> TABLE(ts timestamptz, val float8)`

實作 Largest-Triangle-Three-Buckets 演算法，將大量點壓縮至 `target_points`（必須 `>= 2`），保留首尾點與視覺上的尖峰／低谷，適合前端折線圖呈現。

### 4. 連續狀態事件段（Gaps-and-Islands）
- `yunbao.state_episodes(s state_state, max_gap interval DEFAULT NULL, unit interval DEFAULT '1 second') -> TABLE(state text, is_unknown boolean, start_ts timestamptz, end_ts timestamptz, duration float8, readings bigint)`

將連續相同狀態的心跳合併成單一事件段（含起迄時間、持續時間與筆數）；遇到狀態切換或間隔超過 `max_gap` 時誠實切出 `is_unknown = true` 斷訊段，且各狀態加總與 `state_duration` 完全守恆。

### 5. 桶內 OHLC 與連續時間加權統計
- `yunbao.bucket_ohlc(s series_state, start timestamptz, stop timestamptz, width interval) -> TABLE(bucket_start, bucket_end, open, high, low, close, readings, status)`
- `yunbao.time_weighted_stats(s series_state, method text DEFAULT 'linear', max_gap interval DEFAULT NULL) -> TABLE(twa, stddev, min_val, max_val, open_val, close_val, covered_seconds, gap_seconds, readings)`

一次產出每桶開高低收（空桶明確標記 `status = 'empty'`），以及連續時間精確解析的時間加權平均（`twa`）與時間加權標準差（`stddev`），支援 `linear`／`locf` 與 `max_gap` 斷訊排除。
