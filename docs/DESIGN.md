# 雲豹 yunbao — 設計文件 v0.1（內部，草案）

> 建立：2026-12-16 02:30 臺北。決策者：謙哥（2026-12-16 02:26 臺北定名「雲豹」）。狀態：**原型，不發佈、不推送**。
> 環境：Rocky Linux 10.3 x86_64（rocky2）／PostgreSQL 19.0（/usr/pgsql-19）／rustc 1.100.1／pgrx 0.19.5。
> 依據：/rustboy/2026/12/16/timescaledb-toolkit/series/05_gap_list.md（10 項缺口）、06_function_reference.md（78 列對照）。

## 1. 目標
1. 給 PostgreSQL 一套「時間序列聚合」函式庫，補 PG 19 與 timescaledb-toolkit 的實際缺口（缺口 #1 換表、#2 資料品質、#3 空桶、#10 狀態不透明）。
2. **兩段式模型**：聚合（aggregate）→ 狀態（state）→ 取值（accessor）；狀態可以存進表，之後用 rollup 合併。
3. **公開、有版本的狀態格式**：狀態的文字表示就是 JSON，裡面有版本欄 "v"。
4. **平行聚合**：內部暫存狀態支援 combine／serialize／deserialize，PARALLEL SAFE。
5. 正確性優先：規則寫清楚、可重現、錯誤訊息準確；不沉默吞資料。

## 2. 非目標（v0.1 不做）
- 效能最佳化與任何效能／壓力測試（依常規，要先和謙哥討論）。
- 近似演算法（HLL、t-digest、top-K）、日曆／假日桶、TOU 計費（缺口 #5、#6 留到 v0.2+）。
- 視窗函式的移動聚合（msfunc／minvfunc）。
- 與 TimescaleDB 整合（continuous aggregate）；本庫在純 PG 上運作。
- 跨主版本測試（v0.1 只在 PG 19.0 驗證）。
- 發佈到 PGXN／GitHub（謙哥決定前不推送）。

## 3. 淨室規則（clean-room）
- timescaledb-toolkit 採 Timescale License。**本專案不讀、不抄 toolkit 原始碼**；只依照 ClickHouse、DuckDB、toolkit 的**公開文件所描述的行為**與我們自己的實測輸出設計。
- 參考來源記在 06_function_reference.md（R 編號）；本文件各函式註明參考的行為。
- 本機 /rustboy/2026/12/16/timescaledb-toolkit/src 有 toolkit 原始碼（上一階段為了建置而 clone），開發雲豹時不開啟該目錄的 .rs 檔。

## 4. 授權（暫定）
- **PostgreSQL License**（與 PG 本體相同，雲端業者也能用）。2026-12-16 06:48 謙哥拍板（D1 已決）。

## 5. 命名慣例
- 擴充名稱與 crate 名稱：yunbao。所有物件放在固定 schema **yunbao**（control：schema = yunbao，relocatable = false）。
- 公開函式不加前綴（例：yunbao.counter_agg、yunbao.delta），靠 schema 與參數型別區分；即使同一資料庫也裝了 toolkit（public.counter_agg），型別不同不會衝突，但建議用 schema 限定名稱呼叫。
- 內部支援函式以 yb_ 開頭（yb_points_trans、yb_counter_final…），不屬於公開 API。
- 狀態型別以 _state 結尾：counter_state、series_state。
- 聚合以 _agg 結尾；合併狀態的聚合一律叫 rollup。

## 6. 架構與資料流

```mermaid
flowchart LR
  R[(原始列 ts, value[, epoch])] -->|yb_points_trans 系列| B[內部暫存 PointsState\n點的緩衝 + 參數]
  B -->|平行 worker| S[yb_points_serial → bytea] --> D[yb_points_deserial] --> C[yb_points_combine 串接]
  C --> B
  B -->|FINALFUNC 排序＋去重| F1[counter_state]
  B --> F2[series_state]
  B --> F3[quality jsonb]
  F1 -->|存表| T[(日狀態表)] -->|rollup| F1
  F1 --> A1[delta / rate / drops / ...]
  F2 --> A2[resample 固定格點]
```

模組責任（各只做一件事）：
| 模組 | 責任 | 不做 |
|---|---|---|
| points.rs | 收點（跳過 NULL、檢查有限值）、平行 combine/serialize、排序去重 | 任何計算規則 |
| counter.rs | counter 規則（重置政策、epoch）、counter_state、rollup、accessor | 清洗資料 |
| argminmax.rs | arg_max／arg_min（任意型別） | — |
| series.rs | series_state、resample（LOCF／linear、陳舊→NULL） | 聚合計算 |
| quality.rs | 資料品質計數（缺口、負差、突波、凹陷） | 修正資料 |

**為什麼內部暫存是「點緩衝」而不是邊算邊累加**：平行掃描時每個 worker 拿到的是交錯的資料區塊，時間上會重疊；若 worker 先各自算 delta，combine 時就無法正確接起來。先保留點、在 FINALFUNC 排序後一次計算，任何輸入順序、任何平行切法結果都一樣（順序無關）。代價是每組 O(n) 記憶體（電表一天 96 點、60 天 5,760 點，可接受）。存表與 rollup 用的是精簡的 counter_state（固定大小）。

## 7. 共同語意
- **NULL**：ts 或 value 為 NULL 的列直接略過（同標準聚合）。全部略過或沒有列時，結果為 NULL。
- **非有限值**：value 為 NaN／±Infinity、ts 為 ±infinity → ERROR（不沉默吞掉）。
- **排序**：一律依 ts 由小到大排序後計算，與輸入順序無關。
- **重複時間戳**：同一 ts、同值（且同 epoch）→ 視為重複，只算一次；同一 ts、不同值 → counter_agg／series_agg 報 ERROR；quality_agg 不報錯，計入 conflicts（保留排序後的第一筆）。
- **參數必須一致**：policy、max_gap、spike_threshold 在同一組內必須相同，否則 ERROR。
- **時間單位**：interval 參數不得含月／年（長度不固定）；1 天固定為 24 小時（臺灣無日光節約時間）。

## 8. 函式規格（v0.1）

### 8.1 counter_agg（累計計數器）
```sql
yunbao.counter_agg(ts timestamptz, value float8)                         → counter_state  -- policy = 'reset'
yunbao.counter_agg(ts timestamptz, value float8, policy text)            → counter_state
yunbao.counter_agg(ts timestamptz, value float8, policy text, epoch int8) → counter_state
yunbao.rollup(counter_state) → counter_state
```
相鄰兩點（排序後）的「步驟」規則：
| 情況 | reset（預設，行為同 toolkit 文件描述的 counter 重置） | ignore（行為同 ClickHouse deltaSumTimestamp 文件：負差忽略） |
|---|---|---|
| epoch 不同 | 不計用量，epoch_changes+1 | 同左 |
| d = 新 − 舊 ≥ 0 | delta += d | delta += d |
| d < 0 | 視為歸零重來：delta += 新值；drops+1 | 不計（基準移到新值）；drops+1 |
- policy NULL → 'reset'；其他字串 → ERROR。reset 政策下 value < 0 → ERROR。
- **換表感知（epoch）**：第 4 個參數是表號／段號。epoch 改變的那一步不計入用量（舊表最後讀數與新表第一筆之間的實際用電無法得知，誠實地不算），各段各自依政策計算。NULL epoch 視為一個獨立值（與其他 NULL 相等）。
- **已知限制**：單點暴增（spike）在兩種政策下都會多算（reset 多算約「暴增量 + 新值」，ignore 多算暴增量）；單點 0（glitch）在 reset 下多算約一整個累計值。這是設計如此——清洗交給 quality_agg 找出來、由使用者決定剔除（模組責任分開）。

**rollup 規則**：把多個 counter_state 依 first_ts 排序後依序接起來；兩段之間用上面同一個步驟規則（舊段 last → 新段 first）。
- 兩段時間重疊（前段 last_ts > 後段 first_ts）→ ERROR（不猜）。
- 前段 last_ts = 後段 first_ts：值與 epoch 相同 → 視為同一點，n 少算 1；否則 ERROR。
- policy 不同 → ERROR；版本 v ≠ 1 → ERROR。
- 因為步驟規則相同，**「各日狀態 rollup」＝「整段原始資料直接聚合」**（驗證項 T-C05）。

**accessor**：delta(cs) float8；rate(cs) float8（每秒，= delta ÷ (last_ts − first_ts) 秒；只有一點或時間跨度 0 → NULL）；drops(cs) int8；epoch_changes(cs) int8；num_points(cs) int8；first_time/last_time(cs) timestamptz；first_val/last_val(cs) float8；counter_policy(cs) text。

### 8.2 arg_max／arg_min
```sql
yunbao.arg_max(arg anyelement, val anycompatible) → anyelement
yunbao.arg_min(arg anyelement, val anycompatible) → anyelement
```
- 回傳 val 最大（最小）那一列的 arg（行為同 DuckDB arg_max／ClickHouse argMax 文件）。
- **平手規則（確定性）**：val 相同時，取 **arg 較小**者（依 arg 型別的預設 btree 排序）。arg_max 與 arg_min 相同規則。結果與列的順序無關。
- arg 或 val 為 NULL 的列略過；全部略過 → NULL。
- arg 與 val 的型別都必須有預設 btree 排序（例如 json 沒有 → ERROR）；文字比較使用函式的輸入定序（collation），沒有時用資料庫預設。
- v0.1 不提供 combine（任意型別的 serialize 需要 send/recv，留到 v0.2）：PARALLEL SAFE 但不做部分聚合。

### 8.3 series_agg 與 resample（固定格點重取樣）
```sql
yunbao.series_agg(ts timestamptz, value float8) → series_state
yunbao.resample(s series_state, start timestamptz, stop timestamptz, step interval,
                method text, max_stale interval) → TABLE(ts timestamptz, value float8)
```
- 格點：start + k·step，k = 0,1,…，**半開區間 [start, stop)**。step > 0、不含月；格點數上限 10,000,000（防呆）。
- method = 'locf'：取 ts ≤ t 的最後一點；t − 該點 ts > max_stale → NULL；t 之前沒有點 → NULL。
- method = 'linear'：t 剛好有點 → 該值；否則取前一點 p（ts < t）與後一點 n（ts > t）線性內插；任一側沒有點、或 n.ts − p.ts > max_stale → NULL（不外插）。
- max_stale = NULL → 不限。其他 method → ERROR。任何必要參數為 NULL → 空集合。
- 參考：ClickHouse -Resample、DuckDB ASOF JOIN 的行為；補 toolkit 缺口 #3（空桶）。

### 8.4 quality_agg（資料品質）
```sql
yunbao.quality_agg(ts timestamptz, value float8, max_gap interval, spike_threshold float8) → jsonb
```
排序去重後的點 p[0..n-1]，規則（全部「規則即資料」寫在這裡，程式照做）：
| 鍵 | 規則 |
|---|---|
| rows | 輸入的非 NULL 列數（含重複） |
| points | 去重後點數 |
| duplicates／conflicts | 同 ts 同值／同 ts 不同值 的列數 |
| first_ts／last_ts | 第一／最後一點時間 |
| max_gap_seconds | 相鄰兩點最大間隔（秒） |
| gaps | 相鄰間隔 **>** max_gap 的次數（max_gap NULL → null） |
| negative_deltas | p[i] < p[i−1] 的次數 |
| spikes | 1 ≤ i ≤ n−2，p[i]−p[i−1] > thr **且** p[i]−p[i+1] > thr（單點突起） |
| dips | 1 ≤ i ≤ n−2，p[i−1]−p[i] > thr **且** p[i+1]−p[i] > thr（單點凹陷，例如讀數 0） |
| negative_deltas_unexplained | 負差中，既不是「i 是 dip」也不是「i−1 是 spike」造成的（例如換表、重置） |
- max_gap 必須 > 0；spike_threshold 必須是 > 0 的有限值；NULL → 對應計數為 null。
- 第一點與最後一點不判 spike/dip（缺一側鄰居）——已知限制。
- 結果有 "v": 1。v0.1 不提供 quality 的 rollup（非目標）。

## 9. 狀態格式（公開、有版本）
- **counter_state 文字格式（JSON）**，v = 1：
```json
{"v":1,"policy":"reset","n":96,"first_ts":848...,"first_val":1.0,"first_epoch":null,
 "last_ts":848...,"last_val":2.0,"last_epoch":null,"delta":1.0,"drops":0,"epoch_changes":0}
```
  時間欄位是 PostgreSQL 內部的 microseconds since 2000-01-01 00:00:00 UTC（int8），用 first_time()/last_time() 取 timestamptz。可以 ::text 匯出、::yunbao.counter_state 匯回。
- **series_state**（JSON）：{"v":1,"ts":[…],"vals":[…]}，ts 嚴格遞增。
- 磁碟上的二進位表示由 pgrx 決定（目前是 CBOR），**不是**公開格式；公開格式是上面的 JSON 文字。
- 版本規則：欄位只增不改；讀到不認識的 v → ERROR（不猜）。
- **平行用的 bytea 序列化**（yb_points_serial）只在同一版本的 worker 之間傳遞，不存檔，格式：版本 1 byte、policy 1 byte、max_gap 旗標＋int8、threshold 旗標＋float8、點數 u64、每點（ts int8, value float8, epoch 旗標＋int8），little-endian。

## 10. 平行聚合
- counter_agg、series_agg、quality_agg、rollup：STYPE internal + COMBINEFUNC + SERIALFUNC + DESERIALFUNC，PARALLEL SAFE。combine 只做「串接」，順序無關，所以任何平行切法結果相同（驗證項 T-P01）。
- arg_max／arg_min：PARALLEL SAFE，無 combine（見 8.2）。

## 11. 待謙哥決定
- D1 授權：**已決（2026-12-16 06:48）PostgreSQL License**。LICENSE 檔在專案根目錄，Cargo.toml license = "PostgreSQL"。
- D2 命名：**已決（2026-12-16 06:50）schema yunbao，函式不加前綴**（不和 PG 內建或 Toolkit 撞名；可用 search_path 或 yunbao. 限定名呼叫）。
- D3 狀態時間欄位：**已決（2026-12-16 06:51）維持 int8 微秒**（PG timestamptz 內部表示，無損、無時區問題、合併快）。好讀需求另以 yunbao.explain(state) 處理（待做）。
- D4 spike／dip 規則：**已決（2026-12-16 06:52）預設維持相鄰點絕對差值；新增選用參數 spike_mode => 'delta' | 'rate'（rate＝差值÷時間間隔，仍只看相鄰點，可平行合併）**；相對比例／時間窗不做。（待實作）
- D5 rollup 遇到重疊：**已決（2026-12-16 06:53）預設 ERROR（訊息列出重疊的兩段時間）；新增 on_overlap => 'error' | 'skip_identical'（完全相同的狀態只算一次，部分重疊仍 ERROR）**。手冊要詳細說明：精簡狀態無法對部分重疊去重，需要任意重疊時改用 counter_series_agg + bucket_usage（附範例）。（待實作）（D6、D7 見第 13 節）


## 12. TOU 實測帶回的需求（2026-12-16 02:43 臺北加入；來源：timescaledb-toolkit/series/07_tou_check.md、05_gap_list.md 第 11–15 列）
v0.1 範圍不變，以下列為需求或未來工作：
1. **rollup 不相鄰的狀態**：toolkit 會把中間沒被選進來的區段一起算進去（實測為真值的 1.8–10.8 倍），而且不報錯。
   - v0.1 現況：雲豹遇到**重疊**會報 ERROR；遇到**不相鄰**（中間有空隙）則用步驟規則把空隙接起來。這是為了讓「有離線期間的日狀態 rollup」等於整段直接聚合（T-C11 已驗證）。但如果使用者是自己把中間某天濾掉，那天的用量一樣會被算進來，這點和 toolkit 相同。
   - 需求（v0.2）：counter_state 要記下桶的範圍 [bucket_start, bucket_end)，rollup 才能分辨「桶連續、只是資料有空隙」和「桶不連續」。桶不連續時預設 ERROR，另外提供明確的模式（例如 gap => 'bridge' | 'error' | 'skip'）。→ 待決 D6。
2. **沒有讀數的期間就沒有狀態**，那段能量會整個消失（例如以時段 GROUP BY，整段離線的時段就沒有那一列）。需求：用桶表（generate_series 或日曆表）LEFT JOIN 狀態，搭配 resample 或內插補值；未來可提供「給定桶序列」的聚合。
3. **邊界歸屬**：依前一筆讀數的時間戳歸屬，或用閉區間並把邊界對齊，結果是精確的；依區間結束的時間戳歸屬，會有 1.3–1.4% 的能量放錯時段。需求：v0.2 的分桶與 TOU 函式要把歸屬規則寫成參數（attribution => 'previous' | 'interpolate'），預設不可以用 end-timestamp 歸屬。
4. **15 分鐘桶裡的 delta() 是 0**（桶內只有一筆讀數）。需量要靠內插：v0.1 的 resample（linear）可以先把累計值內插到 15 分鐘格點，再取相鄰差。v0.2 規劃 counter 的「格點 delta」accessor（interpolated delta at grid），並且和第 3 點的歸屬規則共用同一套實作。

## 13. 待決補充
- D6 rollup 遇到不相鄰狀態：**已決（2026-12-16 06:54）counter_agg 加選用桶範圍 [bucket_start, bucket_end)，狀態升 "v":2（仍讀 v1）；有桶範圍時：相鄰照常接起來、不相鄰預設 ERROR；參數 gap => 'error' | 'bridge' | 'skip'（skip＝各段只算內部、不跨空隙；邊界到首筆的小段會漏，精確 TOU 用 bucket_usage，邊界內插留 v0.3）；沒有桶範圍的舊狀態維持現行接法**。手冊要說明 TOU 必須帶桶範圍或用 bucket_usage。（待實作）
- D7 cargo pgrx test：**已決（2026-12-16 06:56）用 pgrx 自管 PG 19（cargo pgrx init --pg19 download）**；SQL 腳本＋VERIFICATION_LOG 仍是主要驗證，pgrx 測試補函數層級邊界情況與日後 CI。系統安裝改用 --pg-config /usr/pgsql-19/bin/pg_config。


## 14. 第二批（v0.2.0，2026-12-16 02:49 起；謙哥授權夜間繼續開發，D1–D7 維持原預設、不做決定）

### 14.1 time_bucket／time_bucket_range（8.5）
```sql
yunbao.time_bucket(width interval, ts timestamptz, origin timestamptz DEFAULT NULL, tz text DEFAULT NULL) → timestamptz
yunbao.time_bucket_range(width interval, ts timestamptz, origin timestamptz DEFAULT NULL, tz text DEFAULT NULL) → tstzrange [start, end)
-- 例：time_bucket('1 day', ts, tz => 'America/New_York')；tz 省略時用 session 的 TimeZone（所以是 STABLE）
```
寬度分三類，每類各有一條規則（規則即資料，寫成表）：
| 寬度 | 規則 | 預設 origin |
|---|---|---|
| 只有月／年（'1 month'、'3 months'、'1 year'） | 在 tz 的當地曆月上切：從 origin 起數幾個月，落在哪一段就是哪一桶 | 當地 2000-01-01 00:00（所以 3 months = 季、1 year = 年） |
| 含日／週（'1 day'、'1 week'、'2 days 12 hours'） | 在 tz 的當地牆鐘時間上用 date_bin 切，再換回 timestamptz；DST 那天是 23h 或 25h | 當地 2000-01-03 00:00（週一，所以週從週一開始） |
| 只有時間（'1 hour'、'15 minutes'、'24 hours'） | 依絕對時間用 date_bin 切（不受 DST 影響，秋令重複的那一小時會分成兩桶） | 當地 2000-01-03 00:00 那個瞬間 |
- 月＋日（或時間）混用 → ERROR；寬度 ≤ 0、infinity → ERROR；NULL → NULL。
- '1 day' 和 '24 hours' 刻意不同：前者照當地日曆，後者照絕對時間（跟 PG interval 的語意一致）。
- origin 的日如果是 31 日，遇到短的月份會落在月底（PG 的月份加法），各桶一律從 origin 起算，不會累積誤差。
- 實作用 plpgsql，交給 PG 的 AT TIME ZONE、date_bin、make_interval 去做；時區規則不自己重寫（依 pg-extension 實務「能交給 PG 內建的就不重做」）。
- DST 春令跳過的當地時刻（某些時區的午夜）由 PG AT TIME ZONE 的規則決定；臺北沒有 DST。

### 14.2 counter_series_agg 與 bucket_usage／bucket_demand（8.6）：解決邊界洩漏
```sql
yunbao.counter_series_agg(ts timestamptz, value float8 [, policy text [, epoch bigint]]) → counter_series_state
yunbao.bucket_usage(s counter_series_state, start timestamptz, stop timestamptz, width interval, max_gap interval DEFAULT NULL)
   → TABLE(bucket_start, bucket_end, usage float8, readings bigint, max_span_seconds float8, status text)
yunbao.bucket_usage(s counter_series_state, buckets tstzrange[], max_gap interval DEFAULT NULL)
   → TABLE(idx int, bucket_start, bucket_end, usage, readings, max_span_seconds, status)    -- 任意區間（TOU 時段實例、曆月）
yunbao.bucket_demand(s counter_series_state, start, stop, width interval DEFAULT '15 minutes', max_gap interval DEFAULT NULL)
   → TABLE(bucket_start, bucket_end, demand float8, status text)    -- demand = usage ÷ 寬度（小時），kWh → kW
```
**模型**（一條規則，所有桶共用）：
1. 排序後的讀數 t_0 < … < t_n，用和 counter_agg 相同的步驟規則累加：A(t_0)=0，A(t_i)=A(t_{i−1})+step_i（reset／ignore 政策；epoch 改變那一步為 0）。
2. U(t) = A 的線性內插；t ≤ t_0 時固定為 A(t_0)，t ≥ t_n 時固定為 A(t_n)。
3. usage(桶) = U(end) − U(start)。

**由此直接得到的性質**：
- **不會洩漏**：每個邊界只算一次 U(邊界)，前一桶的 end 就是下一桶的 start，所以「桶的加總 = 整段 delta」（連續的桶互相抵消；T-B04 實測差 0）。
- **空桶不會消失**：只要在資料範圍內，沒有讀數的桶也有值（內插），readings = 0；完全在資料範圍外的桶 usage = NULL、status = 'no_data'（明確定義的 NULL）。
- **邊界歸屬**：由內插決定，不用「哪筆讀數屬於哪個桶」的歸屬規則，所以沒有 07 說的結束時間歸屬錯置問題。
- **status**：'no_data'（完全在範圍外，NULL）＞ 'partial'（桶超出第一筆或最後一筆讀數，只算到有資料的部分）＞ 'gap'（和桶重疊的讀數對中，間隔超過 max_gap 的，數值是跨缺口內插的）＞ 'ok'。
- **readings**：落在 [start, end) 的讀數筆數；max_span_seconds 是和桶重疊的讀數對中最長的間隔。
- **時間戳抖動**：內插用的是傳入的 ts。讀數的值如果屬於名目時間（例如每 15 分抄表、時間戳有 0–44 秒抖動），呼叫端應該先把 ts 對齊名目時間再傳入（例如 date_bin），結果才會和真值一致（T-B05：名目時間誤差 ≤ 0.001 kWh；實際時間戳最大 2.43 kWh）。v0.2 不替使用者猜要不要對齊（待決 D11）。
- 格點版的 width 不可含月，1 天固定 24 小時；需要曆月或當地日的桶，就用 time_bucket_range 產生 tstzrange[] 傳給區間版。
- 和 rollup 的關係：bucket_usage 用的是完整的讀數序列（counter_series_state，每台每點 8+8+9 bytes），不是 counter_state，所以不會有 rollup 不相鄰的問題（第 12 節第 1 點）。代價是狀態比較大；把 counter_state 加上桶邊界插值，留給 v0.3（D6）。

### 14.3 TOU 第 12 節四點的處理現況
| 第 12 節 | v0.2 現況 |
|---|---|
| 1 rollup 不相鄰 | 未改（D6 待決）；改用 bucket_usage 時不受影響 |
| 2 沒讀數就沒狀態 | 已解決：bucket_usage 對每個輸入的桶都回一列（T-B06：122 個沒讀數的實例都有值） |
| 3 邊界歸屬 | 已解決：邊界內插，不需要歸屬規則（T-B05） |
| 4 15 分鐘 delta = 0 | 已解決：bucket_demand（T-B07：齊全區塊誤差 ≤ 0.004 kW） |

### 14.4 新的待決事項（不影響目前預設）
- D8 純時間寬度的桶：**已決（2026-12-16 06:57）維持照絕對時間切、不加選項**（每個小時桶都真的是一小時；與 PG date_bin 一致；要牆鐘請先 AT TIME ZONE 轉當地時間再切）。
- D9 換表空窗：**已決（2026-12-16 06:58）bucket_usage 新增 status 'epoch_change'（用量照算得出的部分，換表那一步仍為 0）與欄位 unknown_seconds；status 優先順序 no_data > epoch_change > gap > partial > ok**。（待實作）
- D10 跨大缺口的桶：**已決（2026-12-16 06:59）bucket_usage 與 bucket_demand 新增 on_gap => 'interpolate' | 'null'；預設 interpolate（總量守恆，計費對帳用）；null 給畫圖分析用（加總不再等於總用量）；兩種模式 status 都標 'gap'**。（待實作）
- D11 時間戳對齊：**已決（2026-12-16 07:01）內建 snap => interval 與 snap_tolerance => interval（預設不對齊）；容許範圍內對齊到最近格點；超出保留原時間並計數；同格點同值視為重複、不同值 ERROR**。（待實作）
- D12 time_bucket：**已決（2026-12-16 07:02）兩版並存：time_bucket（plpgsql，預設、標準答案）＋time_bucket_rs（Rust，同參數同行為；時區只呼叫 PG 內建函數，不引入外部時區套件）**；兩版對照測試列為 cargo pgrx test 必過；效能測試先討論；有數據後再決定主名稱。時區／日光節約快速路徑見第 15.8 節（07:26–07:28 討論定案：先逐日掃描建轉換表，再分三條路）。（v0.3 實作中）


## 15. v0.3.0 設計（2026-12-16 07:30 臺北起；謙哥 07:07 核准「開始進行吧 我們仔細的測試 發展」）

> 本節是 D3–D6、D9–D12 的實作規格。寫程式前先寫這裡；程式照這裡做。舊章節（8、9、14）仍有效，被本節改到的地方以本節為準。
> **位置參數**：PostgreSQL 的聚合函數不支援具名參數（name => value）也不支援 DEFAULT，所以聚合的新選項一律用**位置參數的多載**；一般函數（bucket_usage、bucket_demand、time_bucket_rs、explain）照常用具名參數與 DEFAULT。這是 PG 的限制，不是設計偏好，手冊要寫清楚。

### 15.1 D3 explain(state) → jsonb
```sql
yunbao.explain(counter_state) → jsonb
yunbao.explain(counter_series_state) → jsonb
yunbao.explain(series_state) → jsonb
```
- 狀態本身維持 int8 微秒（D3 已決）；explain 只是「給人看」的展開，不是另一種存法，也不能匯回。
- 時間欄位轉成 timestamptz 的 JSON 文字（ISO 8601、依 session TimeZone，例如 "2026-10-15T07:20:28+08:00"，和 quality_agg 的 first_ts 同一種寫法）；其他欄位原樣放進去，另外附 span_seconds 等衍生值。
- counter_state：v、policy、n、first_ts/last_ts、first_val/last_val、first_epoch/last_epoch、delta、drops、epoch_changes、span_seconds、bucket_start/bucket_end（v2，沒有就是 null）、skipped_gaps。
- counter_series_state：v、policy、n、first_ts/last_ts、epochs（不同 epoch 的個數）、snap（D11 的對齊參數與計數，沒有對齊就是 null）、points（每點 {ts, val, epoch}，全部列出；explain 是除錯用）。
- series_state：v、n、first_ts/last_ts、points（{ts, val}）。
- quality_agg 本來就回 jsonb，不另外做 explain；rollup 的內部暫存不是公開型別。

### 15.2 D4 quality_agg 的 spike_mode
```sql
yunbao.quality_agg(ts, value, max_gap interval, spike_threshold float8)                    -- 同 v0.2（= 'delta'）
yunbao.quality_agg(ts, value, max_gap interval, spike_threshold float8, spike_mode text)   -- 'delta' | 'rate'
```
| spike_mode | 突波（i 為中間點，1 ≤ i ≤ n−2） | 凹陷 |
|---|---|---|
| delta（預設） | p[i]−p[i−1] > thr 且 p[i]−p[i+1] > thr | p[i−1]−p[i] > thr 且 p[i+1]−p[i] > thr |
| rate | (p[i]−p[i−1]) ÷ Δt₁ > thr 且 (p[i]−p[i+1]) ÷ Δt₂ > thr，Δt 以**小時**計 | 同理，方向相反 |
- rate 的門檻單位是「值的單位 ÷ 小時」，例如 kWh 讀數就是 kW。
- 仍然只看相鄰點，內部暫存一樣是點緩衝，所以平行合併結果不變。
- spike_mode NULL → 'delta'；其他字串 → ERROR；同一組必須一致。結果 jsonb 增加 "spike_mode" 鍵；"v" 維持 1（只增欄位）。
- negative_deltas_unexplained 的判定沿用 spike/dip 旗標，所以會跟著 spike_mode 改變。

### 15.3 D5 rollup 遇到重疊
```sql
yunbao.rollup(counter_state)                                  -- on_overlap 'error'、gap 'error'
yunbao.rollup(counter_state, on_overlap text, gap text)       -- NULL 代表預設值
```
- 重疊的定義：排序後前一段的讀數時間 last_ts > 後一段的 first_ts；或兩段都有桶範圍（15.4）而桶範圍重疊。
- 預設 'error'：錯誤訊息列出兩段的讀數時間 [first_ts, last_ts]，有桶範圍時也列出桶範圍，並提示 on_overlap 'skip_identical' 只處理完全相同的狀態。
- 'skip_identical'：和前一段**所有欄位都相同**（v、policy、n、時間、值、epoch、delta、drops、epoch_changes、桶範圍、skipped_gaps）的狀態只算一次；部分重疊或時間相同但內容不同 → 仍然 ERROR。
- 判斷「相同」是在排序後逐段比對前一個被接受的狀態，所以同一份狀態出現三次也只算一次。
- 只靠精簡狀態不可能對部分重疊去重（中間讀數沒有保存），需要時改用 counter_series_agg + bucket_usage（MANUAL_TODO 第 1 條）。

### 15.4 D6 桶範圍與 rollup 的 gap 模式（狀態升為 v2）
```sql
yunbao.counter_agg(ts, value, policy text, epoch bigint, bucket tstzrange) → counter_state   -- bucket = [bucket_start, bucket_end)
-- 例：counter_agg(ts, kwh, 'reset', NULL, yunbao.time_bucket_range('1 day', ts))   （GROUP BY 同一個桶）
```
- **狀態格式 v2**：新增 bucket_start、bucket_end（int8 微秒，可為 null）、skipped_gaps（int8，預設 0）。新產生的狀態一律 "v":2；讀到 "v":1 照常接受（缺的欄位當 null／0）；其他版本 ERROR。
- bucket 必須是有限、非空、下界含、上界不含的區間（'[)'）；否則 ERROR。同一組的 bucket 必須相同（同 policy 規則）。bucket 為 NULL 等同不帶桶範圍。
- 讀數必須落在 [bucket_start, bucket_end]（上界**含**，允許「邊界讀數同時給前後兩桶」的閉區間做法）；超出 → ERROR。
- rollup 排序：依 (bucket_start 或 first_ts, first_ts, last_ts)。
- 兩段都有桶範圍時，看前一段累計的 bucket_end 和後一段的 bucket_start：
| 關係 | gap 'error'（預設） | 'bridge' | 'skip' |
|---|---|---|---|
| 相等（相鄰） | 照常接起來（步驟規則，同 v0.2） | 同左 | 同左 |
| 前 end < 後 start（不相鄰） | ERROR（訊息列出兩個桶範圍與空隙長度） | 照 v0.2 接起來（空隙裡的用量算進來） | 不跨空隙：delta 只加後一段自己的 delta，skipped_gaps + 1 |
| 前 end > 後 start | 重疊（15.3） | 重疊 | 重疊 |
- 任一段沒有桶範圍（v1 狀態或沒帶 bucket）：那一對維持 v0.2 的接法（bridge）。這是相容性的選擇，手冊要警告：算 TOU 一定要帶桶範圍，或直接用 bucket_usage。
- 結果的桶範圍：所有輸入都有桶範圍時 = [最小 bucket_start, 最大 bucket_end)；否則 null。skip 的結果桶範圍包住空隙，skipped_gaps 記下跳過幾次。
- **'skip' 的已知誤差**：每段只算第一筆到最後一筆讀數之間，桶邊界到第一筆（或最後一筆到桶邊界）那一小段會漏掉；15 分鐘抄表最多約一個間隔。若狀態是用「閉區間 + 名目時間」產生（邊界讀數同時給前後兩桶），這個誤差就只剩讀數四捨五入。精確 TOU 用 bucket_usage（邊界內插）。
- policy 不同、版本不認識 → ERROR（同 v0.2）。

### 15.5 D9 bucket_usage 的 epoch_change 與 unknown_seconds
- 「換表步」= 相鄰兩筆讀數 epoch 不同的那一對 (t_{i−1}, t_i)；累計用量 A 在那一步不增加（同 v0.2）。
- 每個桶新增欄位 **unknown_seconds**（float8）：和桶 (start, end) 重疊的換表步，重疊時間的總秒數。沒有換表步 = 0；no_data 桶 = NULL。
- status 優先順序（取最嚴重的一個）：**no_data > epoch_change > gap > partial > ok**。
  - 注意：v0.2 是 partial > gap，v0.3 依謙哥 D9 的決定改為 gap > partial（同時是 partial 又跨缺口的桶，現在標 gap）。
- usage 照「算得出的部分」給（換表那一步仍是 0），不改成 NULL。
- bucket_usage 兩個版本（格點版、tstzrange[] 版）都加 unknown_seconds 欄位（放在 max_span_seconds 後面）；bucket_demand 不加欄位，但 status 一樣會出現 epoch_change。

### 15.6 D10 on_gap
```sql
bucket_usage(s, start, stop, width, max_gap DEFAULT NULL, on_gap text DEFAULT 'interpolate')
bucket_usage(s, buckets tstzrange[], max_gap DEFAULT NULL)                                  -- 同 v0.2，固定 'interpolate'
bucket_usage_ranges(s, buckets tstzrange[], max_gap DEFAULT NULL, on_gap text DEFAULT 'interpolate')   -- v0.3 新增
bucket_demand(s, start, stop, width DEFAULT '15 minutes', max_gap DEFAULT NULL, on_gap text DEFAULT 'interpolate')
```
- 「跨缺口」= 和桶 (start, end) 重疊的讀數對中，有間隔 > max_gap 的（和 status 'gap' 同一個判定，但獨立計算，所以桶的 status 是 epoch_change 時也照樣判斷）。
- 'interpolate'（預設）：同 v0.2，跨缺口的桶用內插值，總量守恆。
- 'null'：跨缺口的桶 usage（demand）= NULL；status 仍然是依優先順序的那一個（通常是 'gap'）。加總不再等於總用量。
- **實作時修正（2026-12-16 07:40）**：原設計把 on_gap 加在 bucket_usage(s, tstzrange[], …) 的第 4 個參數，實測（sql/36 第 1 次）發現這會讓 v0.2 最常見的格點寫法 bucket_usage(s, '2026-10-16 00:00+08', '2026-12-15 00:00+08', '15 minutes')（未加型別的文字常數）變成「函式不是唯一」的錯誤：兩個多載都有 4 個參數，PG 無法決定第 2 個文字常數是 timestamptz 還是 tstzrange[]。所以 tstzrange[] 版維持 v0.2 的 2–3 個參數，on_gap 改放在新函數 bucket_usage_ranges；結果欄位兩者相同。待謙哥確認名稱。
- on_gap = 'null' 但 max_gap 是 NULL → ERROR（沒有門檻就沒有「缺口」，多半是寫錯）；其他字串 → ERROR；NULL → 'interpolate'。

### 15.7 D11 counter_series_agg 的時間戳對齊
```sql
yunbao.counter_series_agg(ts, value, policy text, epoch bigint, snap interval, snap_tolerance interval) → counter_series_state
-- 例：counter_series_agg(ts, kwh, 'reset', NULL, '15 minutes', '2 minutes')
```
- 格點：以 PostgreSQL 時間零點 2000-01-01 00:00:00 UTC 起算的 k × snap（絕對時間，和時區無關；臺北 +8、加爾各答 +5:30 的 15 分格點都對得上）。snap 不可含月，> 0；snap_tolerance ≥ 0；兩者都 NULL → 不對齊；只給一個 → ERROR。
- 每筆讀數找**最近**的格點（不是往下取整）；剛好在兩格中間時取較早的格點。距離 ≤ snap_tolerance → 時間改成格點；超出 → 保留原時間並計入 snap_outliers。
- 對齊後同一格點有兩筆：值與 epoch 相同 → 當重複，只留一筆（計入 snap_merged）；不同 → ERROR（訊息列出格點與兩筆的原始時間、值）。
- counter_series_state 新增欄位（只增欄位，"v" 維持 1）：snap_us、snap_tolerance_us（沒有對齊為 null）、snapped（被移動的筆數）、snap_outliers、snap_merged。accessor：snap_outliers(counter_series_state) → bigint；explain() 也會列出全部。
- 為什麼對齊放在聚合裡：T-B05 實測，實際時間戳（0–44 秒抖動）直接內插最大誤差 2.43 kWh，對齊名目時間後 ≤ 0.001 kWh；date_bin 往下取整會把提早幾秒的讀數（例如 10:14:58）放到前一格。

### 15.8 D12 time_bucket_rs（Rust 版，兩版並存）
```sql
yunbao.time_bucket_rs(width interval, ts timestamptz, origin timestamptz DEFAULT NULL, tz text DEFAULT NULL) → timestamptz
yunbao.time_bucket_range_rs(width interval, ts timestamptz, origin timestamptz DEFAULT NULL, tz text DEFAULT NULL) → tstzrange
```
- 參數、NULL 規則、錯誤條件和 14.1 的 plpgsql 版完全相同；plpgsql 版仍是預設與標準答案。
- **時區只問 PG**：UTC→當地用 PG 的 timestamptz_zone（= ts AT TIME ZONE z），當地→UTC 用 timestamp_zone（= 當地時間 AT TIME ZONE z），都透過 DirectFunctionCall 呼叫 PG 內建函數；不引入 chrono-tz 或任何外部時區資料。曆法（年月日、月份加法、日數）和 date_bin 的整數運算在 Rust 裡做，規則照 PG（proleptic Gregorian、月份加法遇短月落在月底、date_bin 向負無限取整）。
- **時區偏移表（每次查詢一份）**：偏移 off(t) = timestamptz_zone(z, t) − t（微秒）。快取放在呼叫點的 fn_extra（記憶體在 flinfo->fn_mcxt，查詢結束就釋放，不跨查詢保留），以時區文字為鍵。
  - 純量函數一次只看到一個 ts，看不到整批資料的範圍，所以「先掃整段」改成**等價的漸進做法**：快取記住已掃描的範圍 [lo, hi] 與其中的轉換表；新的時間點（含 ±2 天的安全邊界、以及桶的起點與終點）落在範圍外時，就把範圍往外延伸（每次至少延伸 400 天）並只掃新增的那一段。資料依時間排序時，一年的資料只延伸一兩次；任何順序結果都一樣，差別只在掃描次數。
  - **掃描**：從範圍起點每 1 天問一次 PG 的偏移；相鄰兩天偏移不同，就在那一天內二分搜尋到確切的轉換微秒（第一個出現新偏移的瞬間）。找到後再檢查轉換點的偏移是否等於那天終點的偏移；不相等代表同一天內有第二次轉換，繼續找，並把這份快取標成「不規則」。
  - **頭尾偏移相同不代表中間沒變**（例如 1 月到隔年 1 月的柏林）：所以一定要逐日掃描，不能只比兩端。
  - 範圍延伸後總長超過 200 年 → 標成「不規則」（退回逐筆，避免一次掃幾萬天）。
- **三條路**：
  1. 範圍內沒有任何轉換（臺北、東京、UTC 的近代資料）：當地 = ts + 固定偏移，切桶，再減回固定偏移，全部整數運算，不再呼叫 PG。
  2. 有轉換：UTC→當地一律查表（每個時間點都精確，轉換表完整）。當地→UTC 時，若當地時間落在某個轉換的「危險區」[T + min(舊偏移, 新偏移), T + max(舊偏移, 新偏移))（春令跳過或秋令重複的那段當地時間），就呼叫 PG 的 timestamp_zone（讓 PG 依它自己的規則決定，例如紐約 02:30 不存在、01:30 重複）；不在危險區就用該段的偏移做整數運算。所以只有含轉換點的桶走仔細計算。
  3. 不規則（兩次轉換相隔不到 1 天，或範圍太大）：整份快取退回逐筆呼叫 PG（等同 plpgsql 版的算法，只是在 Rust 裡做），保證正確。
- **已知假設**：逐日取樣看不到「同一天內轉過去又轉回來、兩端偏移相同」的情形。目前 PG 內建的 tz 資料沒有這種情形（最密的摩洛哥齋月轉換也相隔數週），寫進文件並由對照測試把關；萬一 tz 資料出現這種情形，結果仍由 PG 決定的偏移查表，但那一天裡的轉換會漏看（這就是為什麼對照測試是必過測試）。
- 純時間寬度（'1 hour'、'15 minutes'）只有預設 origin 需要時區（當地 2000-01-03 00:00 換成瞬間），每個時區只問 PG 一次；有給 origin 就完全不碰時區。
- **對照測試（必過）**：cargo pgrx test 與 sql/37 都要求 Rust 版與 plpgsql 版逐筆相同（timestamptz 與 tstzrange 都比）：
  - 14.1 的格點：2026 全年每 37 分 13 秒（14,123 點）× 臺北／紐約／倫敦 × hour／day／week／month／quarter／year。
  - 轉換日附近：每個時區、每個轉換點前後 ±36 小時每 7 分 30 秒取點（再加 ±1 秒、±1 微秒的點），寬度 15 分、1 小時、1 天、1 週、1 月、'2 days 12 hours'，預設 origin 與自訂 origin 各一。時區：Asia/Taipei（含 1974–1975 日光節約）、Europe/Berlin、America/New_York、Australia/Sydney（南半球）、Australia/Lord_Howe（30 分鐘日光節約）、Pacific/Apia（2011-12-30 整天跳過）、Africa/Casablanca（齋月）、UTC。
  - 錯誤訊息與 NULL 規則和 plpgsql 版相同。
- 效能：**不在本次測**。計畫寫在 docs/PERF_PLAN_time_bucket.md，等謙哥討論後才跑。

## 16. D13 命名（2026-12-16 10:55 臺北，謙哥同意；2026-12-16 20:15 寫入）

- `bucket_usage_ranges`：範圍清單要指定 `on_gap` 時使用 `bucket_usage_ranges(s, buckets, max_gap, on_gap)`。`bucket_usage(s, buckets, max_gap)` 維持 v0.2 的參數個數，固定 `'interpolate'`。
- `time_bucket`：plpgsql 版是主名稱，也是參考答案。
- `time_bucket_rs`：Rust 版，保留作交叉比對，不當主名稱。

