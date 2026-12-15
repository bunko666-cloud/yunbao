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
- 暫定 **PostgreSQL License**（與 PG 本體相同，雲端業者也能用）。最終由謙哥決定（待決 D1）。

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
- D1 授權：PostgreSQL License（暫定）或 Apache-2.0。
- D2 命名：函式不加前綴放 schema yunbao（目前做法），或加 yb_ 前綴放 public（好處：不用 search_path；壞處：名稱長）。
- D3 counter_state 的時間欄位：現在是 int8 微秒（精簡、無時區問題）；要不要改成 ISO 字串（好讀、較大）。
- D4 spike／dip 規則只看相鄰點差值；要不要加上「相對比例」或「時間窗」版本。
- D5 rollup 遇到重疊直接 ERROR；要不要提供「容忍重疊、以時間為準去重」的變體。（D6、D7 見第 13 節）


## 12. TOU 實測帶回的需求（2026-12-16 02:43 臺北加入；來源：timescaledb-toolkit/series/07_tou_check.md、05_gap_list.md 第 11–15 列）
v0.1 範圍不變，以下列為需求或未來工作：
1. **rollup 不相鄰的狀態**：toolkit 會把中間沒被選進來的區段一起算進去（實測為真值的 1.8–10.8 倍），而且不報錯。
   - v0.1 現況：雲豹遇到**重疊**會報 ERROR；遇到**不相鄰**（中間有空隙）則用步驟規則把空隙接起來。這是為了讓「有離線期間的日狀態 rollup」等於整段直接聚合（T-C11 已驗證）。但如果使用者是自己把中間某天濾掉，那天的用量一樣會被算進來，這點和 toolkit 相同。
   - 需求（v0.2）：counter_state 要記下桶的範圍 [bucket_start, bucket_end)，rollup 才能分辨「桶連續、只是資料有空隙」和「桶不連續」。桶不連續時預設 ERROR，另外提供明確的模式（例如 gap => 'bridge' | 'error' | 'skip'）。→ 待決 D6。
2. **沒有讀數的期間就沒有狀態**，那段能量會整個消失（例如以時段 GROUP BY，整段離線的時段就沒有那一列）。需求：用桶表（generate_series 或日曆表）LEFT JOIN 狀態，搭配 resample 或內插補值；未來可提供「給定桶序列」的聚合。
3. **邊界歸屬**：依前一筆讀數的時間戳歸屬，或用閉區間並把邊界對齊，結果是精確的；依區間結束的時間戳歸屬，會有 1.3–1.4% 的能量放錯時段。需求：v0.2 的分桶與 TOU 函式要把歸屬規則寫成參數（attribution => 'previous' | 'interpolate'），預設不可以用 end-timestamp 歸屬。
4. **15 分鐘桶裡的 delta() 是 0**（桶內只有一筆讀數）。需量要靠內插：v0.1 的 resample（linear）可以先把累計值內插到 15 分鐘格點，再取相鄰差。v0.2 規劃 counter 的「格點 delta」accessor（interpolated delta at grid），並且和第 3 點的歸屬規則共用同一套實作。

## 13. 待決補充
- D6 rollup 遇到不相鄰狀態：v0.1 是接起來；v0.2 加上桶範圍後，預設要 ERROR 還是接起來。
- D7 cargo pgrx test：pgrx 的測試框架要把擴充裝進 pg_config 指到的系統 PG 目錄，用一般使用者會 Permission denied。可以改用 pgrx 自己管理的 PG 19（cargo pgrx init 下載編譯，約多 1 GB）讓測試能跑，或維持現在 SQL 腳本驗證的做法。
