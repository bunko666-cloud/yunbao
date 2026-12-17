# 雲豹 yunbao — 應用情境清單（SCENARIOS，草稿）

<p><a href="SCENARIOS.en.md">English</a> | <strong>繁體中文</strong></p>

> 建立：2026-12-16 08:03 臺北（草稿，**待謙哥討論**：增刪情境、調整順序）。
> 依據：DESIGN.md（第 14、15 節）、MANUAL_TODO.md（15 項）、TEST_LIST.md、VERIFICATION_LOG.md、sql/ 驗證腳本與 yunbao/src/lib.rs 的函式定義。函式簽名照 v0.3.0（HEAD c987eb7）的程式碼抄寫。
> 本文件**沒有執行任何新測試或 SQL**；文中引用的數字全部來自 VERIFICATION_LOG.md 已通過的紀錄。
> 文章流程：每個情境先寫**底稿**（內部、直接、含硬核驗證，不發佈），再潤飾成**發行版**。發行版前半用故事和平白的說明，後半放驗證；**發行版不出現內部機器名稱（例如內部測試機代稱）和內部路徑**，環境只寫指令查到的正式規格（例如「Rocky Linux 10.3 x86_64、PostgreSQL 19.0」）。
> 範圍：只做功能驗證（手算或純 SQL 對照），**不做效能、空間、壓力測試**（要先和謙哥討論）。

## 0. 共同的示範資料（schema m）

| 物件 | 內容 |
|---|---|
| m.meter | 100 台電表（住宅、商業、工業；地區如高雄、桃園、新北） |
| m.reading_15m | 累計 kWh 讀數 566,483 筆，每 15 分鐘一筆，2026-10-16 ～ 2026-12-15（臺北時間）；時間戳有 0–44 秒抖動 |
| m.rd | reading_15m 加上格點編號 r 與名目時間 nom（2026-10-16 00:00+08 + r × 15 分） |
| m.mclass | clean 80 台、dirty 20 台（注入過單點 0、突波、換表） |
| m.inject_log | 注入事件 131 筆：offline 82、trip 23、replacement 10、relay_off 6、glitch_zero 5、spike 4 |
| m.truth_kw15、m.truth_daily | 產生器真值（每 15 分鐘區塊的電量、每日真值） |
| m.power_sample | 瞬時 kW 取樣 648,218 筆 |
| 時段表 A／B／C | 測試用的簡化時間電價時段（sql/34），例如 A：平日 06–11、14–24 為半尖峰，其餘與週日為離峰；實例數 A 204、B 186、C 105 |

發行版提到資料時寫「模擬的 100 台智慧電表、15 分鐘累計讀數、兩個月」，不寫 schema 名稱以外的內部細節。

## 1. 總表

| # | 情境 | 主要函式與選項 | 示範資料 | 驗證方式 | 依據（測試 ID／MANUAL_TODO） | 狀態 |
|---|---|---|---|---|---|---|
| S1 | 抄表時間不整齊：對齊到 15 分鐘格點 | counter_series_agg(ts, value, policy, epoch, snap, snap_tolerance)、snap_outliers()、bucket_usage | 80 台乾淨電表（抖動 0–44 秒）＋手算小資料 | 對齊後 vs 名目時間結果（差 0）；vs 真值；手算 | T-S01、T-S02、T-B05；MT 6、15 | 草稿 |
| S2 | 批次重跑：同一天的日狀態重複寫入 | counter_agg(…, bucket)、rollup(cs, on_overlap, gap)、on_overlap 'skip_identical' | 100 台日狀態 6,083 個，11/01 重插一次、11/02 前 10 台重插兩次 | 去重後 vs 無重複 rollup（文字相同）vs 整段直接聚合 | T-C13、T-C14；MT 1、10 | 草稿 |
| S3 | 時間電價（TOU）計費：每個時段用了幾度 | time_bucket_range、bucket_usage(s, buckets tstzrange[], max_gap)、bucket_usage_ranges | 80 台乾淨電表，時段表 A（204 個實例） | vs 純 SQL 邊界內插；名目時間 vs 真值；加總 = delta | T-B05、T-B06；MT 4 | 草稿 |
| S4 | 月報把尖峰時段加總：重現 1.80／10.80／2.49 倍 | counter_agg(…, bucket tstzrange)、rollup(cs, NULL, 'error'｜'bridge'｜'skip')、skipped_gaps() | 80 台乾淨電表，時段表 A／B／C，每個時段實例一個帶桶狀態 | 按月 rollup 的 bridge vs v0.2 不帶桶 vs 先前 TOU 實測倍數；skip vs 各實例 delta 合計；真值比例 | T-C15、T-C16、T-C17；MT 2、10、11 | 草稿 |
| S5 | 斷線補傳：把正常的補傳誤判成突波 | quality_agg(ts, value, max_gap, spike_threshold[, spike_mode])，spike_mode 'delta'｜'rate' | 手算：離線 2 小時後補回 8 kWh；另有真突波與凹陷；100 台電表 | 手算；rate 模式 vs 純 SQL（差值 ÷ 小時） | T-Q01–T-Q04；MT 9 | 草稿 |
| S6 | 換錶（或歸零）：換表空窗的用電不知道 | counter_series_agg(ts, value, 'reset', epoch)、bucket_usage／bucket_demand 的 status 'epoch_change'、unknown_seconds | 10 台換表電表＋手算（換表空窗 15 分、之後斷 75 分） | 手算；純 SQL 找換表步；Σusage = delta(counter_agg 帶 epoch) | T-C03、T-C12、T-B08、T-B09；MT 4、12 | 草稿 |
| S7 | 斷線期間的需量：內插還是留空 | bucket_demand(s, start, stop, width, max_gap, on_gap)、bucket_usage(…, on_gap)、bucket_usage_ranges(s, buckets, max_gap, on_gap) | 100 台電表，15 分鐘格點，max_gap 20 分；手算 | interpolate 合計 = delta；null 的 NULL 位置 = 純 SQL 跨缺口桶 | T-B07、T-B08、T-B10、T-B08b；MT 5、14 | 草稿 |
| S8 | 跨國工廠日報：臺北、柏林、紐約與日光節約 | time_bucket／time_bucket_range（plpgsql）、time_bucket_rs／time_bucket_range_rs（Rust）、yb_tz_transitions | 手工時間點（DST 轉換日前後）＋示範電表讀數 | 兩版逐筆相同；vs date_trunc／date_bin；DST 日 23／25 小時 | T-T01–T-T07；MT 3、7、13 | 草稿 |
| S9 | 狀態看不懂：用 explain() 除錯 | explain(counter_state／counter_series_state／series_state) → jsonb | 手算 3 筆讀數＋v1 舊狀態文字 | explain 的時間與欄位 = accessor；session TimeZone 改變時顯示跟著變 | T-E01、T-C09；MT 8 | 草稿 |

### 建議順序（由淺入深、由貼近生活到專業）
1. **S1 抄表時間不整齊**：每個人都看得懂「10:14:58 算哪一格」，而且 S3、S4 的精確度都靠它。
2. **S3 時間電價計費**：最貼近臺灣讀者（電費單），展示雲豹的核心 bucket_usage。
3. **S2 批次重跑重複**：資料工程日常，故事簡單，帶出 rollup 與狀態表。
4. **S4 月報 rollup 多算**：接在 S3 後面，說明什麼時候不能把狀態直接 rollup。
5. **S5 斷線補傳**：資料品質，故事好講。
6. **S6 換錶**：誠實處理「不知道」的用電。
7. **S7 斷線期間的需量**：契約容量與需量，接在 S6 之後（換表停機本身就是長缺口）。
8. **S8 跨國工廠與日光節約**：國際情境，概念較多。
9. **S9 explain() 除錯**：工具篇，可以放最後，也可以拆成每篇的除錯小節。

可以合併的：S3＋S4（同一張電費單的兩種算法）、S6＋S7（都是「缺資料」的誠實處理）。建議先保持分開，討論後再決定。

---

## S1　抄表時間不整齊：對齊到 15 分鐘格點

**故事**：社區的智慧電表說好每 15 分鐘回報一次，但通訊會慢一點，實際收到的時間是 00:00:28、00:15:12、00:30:00……偶爾還會提早幾秒，例如 10:14:58。物業要算每 15 分鐘的用電，這些「差不多」的時間會不會有影響？

**問題與天真寫法的陷阱**：
- 直接用實際時間戳做線性內插，讀數的值其實屬於名目時間，時間一歪，邊界分到的電量就錯。T-B05 紀錄：實際時間戳 vs 真值最大誤差 2.43 kWh（平均 0.0715）。
- 用 date_bin 往下取整：提早幾秒的 10:14:58 會被放到前一格 10:00，而不是 10:15。

**雲豹用法**（聚合不支援具名參數，snap 只能用位置參數）：
~~~sql
yunbao.counter_series_agg(ts timestamptz, value float8, policy text, epoch bigint,
                          snap interval, snap_tolerance interval) → counter_series_state
-- 例
SELECT meter_id,
       yunbao.counter_series_agg(ts, kwh, 'reset', NULL, '15 minutes', '2 minutes') AS s
FROM m.reading_15m GROUP BY meter_id;
SELECT yunbao.snap_outliers(s);          -- 超出容許範圍、保留原時間的筆數
SELECT yunbao.explain(s) -> 'snap';      -- snapped／snap_outliers／snap_merged
~~~
規則：找**最近**的格點（格點從 2000-01-01 00:00 UTC 起算的絕對時間）；距離 ≤ snap_tolerance 才移動；剛好在兩格中間取較早的格點；對齊後同格點同值視為重複（snap_merged），不同值 ERROR；兩個參數都 NULL = 不對齊，只給一個 ERROR。

**示範資料**：80 台乾淨電表的實際讀數；另用手算小資料（10:14:58、10:44:59 與 10:45:01 同值、10:37:30 超出容許）。

**驗證**：
- 手算（T-S01）：10:14:58 → 10:15；10:37:30 保留並計 1；10:44:59 與 10:45:01 合併。
- 80 台（T-S02）：對齊後的點與 counter_series_agg(nom, kwh) 完全相同；時段 A 的 usage vs 名目時間結果差 0；邊界齊全時 vs 真值最大 0.000989 kWh。
- 依據：T-S01、T-S02、T-B05；MANUAL_TODO 6、15。

**狀態**：草稿。

## S2　批次重跑：同一天的日狀態重複寫入

**故事**：資料平台每天凌晨把每台電表的「日狀態」算好存進彙總表。某天排程失敗後重跑，11/01 的狀態又寫了一次；11/02 甚至跑了三次。月底把日狀態 rollup 成月用量時，數字會不會重複計算？

**問題與天真寫法的陷阱**：
- 如果 rollup 靜靜地把重複狀態接起來，同一天的用量會被算兩次，而且沒有任何警告。
- 另一個極端是「重疊一律略過」，但部分重疊（例如日曆日和中午到隔天中午）內容不同，略過就會算錯。

**雲豹用法**：
~~~sql
yunbao.counter_agg(ts timestamptz, value float8, policy text, epoch bigint, bucket tstzrange) → counter_state
yunbao.rollup(counter_state) → counter_state
yunbao.rollup(counter_state, on_overlap text, gap text) → counter_state
-- 日狀態
SELECT meter_id, yunbao.time_bucket('1 day', ts) AS d,
       yunbao.counter_agg(ts, kwh, 'reset', NULL, yunbao.time_bucket_range('1 day', ts)) AS cs
FROM m.reading_15m GROUP BY 1, 2;
-- 月報：完全相同的狀態只算一次
SELECT meter_id, yunbao.delta(yunbao.rollup(cs, 'skip_identical', 'bridge')) FROM daily_state GROUP BY 1;
~~~
預設 on_overlap 'error'，訊息列出兩段的讀數時間（有桶範圍時也列出桶範圍），並提示 skip_identical 只處理完全相同的狀態。部分重疊、同一時段但內容不同（例如讀數差 0.001）仍然 ERROR。精簡狀態只記頭尾，無法對部分重疊去重；需要任意重疊時改用 counter_series_agg + bucket_usage。

**示範資料**：100 台電表的日狀態 6,083 個；模擬重跑：11/01 全部再插一次、11/02 前 10 台再插兩次（多 120 列）。

**驗證**（T-C14）：rollup(cs, 'skip_identical', 'bridge') 每台結果文字與無重複的 rollup 完全相同（0／100 不同）；vs 整段直接 counter_agg，delta 最大差 3.78e-10、n 不同 0。預設模式對重複 ERROR（T-C13 檢查部分重疊的訊息）。依據：T-C13、T-C14；MANUAL_TODO 1、10。

**狀態**：草稿。

## S3　時間電價（TOU）計費：每個時段用了幾度

**故事**：工廠簽了台電時間電價，尖峰、半尖峰、離峰每度單價不同。會計月底要知道「半尖峰用了幾度、離峰用了幾度」，但電表只每 15 分鐘回報一次累計讀數，時段交界（例如 06:00）不一定剛好有讀數。

**問題與天真寫法的陷阱**：
- 依讀數時間 GROUP BY 時段：交界附近的用電會被整段歸到前一個或後一個時段；先前 TOU 實測，結束時間歸屬會讓 1.3–1.4% 的電量放錯時段，一般 GROUP BY 漏 4.36%。
- 整個時段都沒有讀數（離線）時，GROUP BY 根本不會產生那一列，那段電量消失。
- 用實際時間戳內插，抖動造成最大 2.43 kWh 誤差（見 S1）。

**雲豹用法**：
~~~sql
yunbao.time_bucket_range(width interval, ts timestamptz, origin timestamptz DEFAULT NULL, tz text DEFAULT NULL) → tstzrange
yunbao.bucket_usage(s counter_series_state, buckets tstzrange[], max_gap interval DEFAULT NULL)
   → TABLE(idx int, bucket_start, bucket_end, usage, readings, max_span_seconds, unknown_seconds, status)
yunbao.bucket_usage_ranges(s counter_series_state, buckets tstzrange[], max_gap interval DEFAULT NULL,
                           on_gap text DEFAULT 'interpolate')   -- 結果欄位相同
-- 例：每台電表，對時段實例清單算用量
SELECT x.meter_id, b.idx, b.usage, b.status
FROM (SELECT meter_id, yunbao.counter_series_agg(nom, kwh) s FROM m.rd GROUP BY 1) x
CROSS JOIN LATERAL yunbao.bucket_usage(x.s, (SELECT array_agg(tstzrange(t0, t1) ORDER BY inst_id) FROM tou_inst), '20 minutes') b;
~~~
模型：把累計用量在相鄰讀數之間線性內插，桶的用量 = U(結束) − U(開始)，邊界只算一次，所以不會洩漏；沒有讀數的時段也有一列（內插值）。

**示範資料**：80 台乾淨電表；時段表 A（204 個實例、203 個邊界）。發行版可以把時段表換成讀者熟悉的台電時段名稱，但要註明是示範用。

**驗證**：
- 實際時間戳 vs 純 SQL 邊界內插：16,320 列最大差 2.91e-11（T-B05）。
- 名目時間 vs 真值：邊界讀數齊全 15,934 列最大誤差 0.00099 kWh；邊界缺讀數的 386 列最大 256.8 kWh（跨離線內插造成的錯置，屬資料缺漏）。
- 空實例：122 個完全沒讀數的實例都有值（T-B06）；每台實例加總 = delta。
- 依據：T-B05、T-B06；MANUAL_TODO 4。

**狀態**：草稿。

## S4　月報把尖峰時段加總：重現 1.80／10.80／2.49 倍

**故事**：另一家公司不存原始讀數，只每天把「每個時段」的精簡狀態存起來，月底再把同一個時段的狀態 rollup 起來。結果半尖峰的月用量變成真值的好幾倍，而且沒有任何錯誤訊息。

**問題與天真寫法的陷阱**：
- 同一個時段的各個實例中間隔著其他時段，例如今天 06–11 的半尖峰和下一天 06–11 的半尖峰，中間隔著下午和晚上。精簡狀態只記頭尾，rollup 會把中間其他時段的用電也接進來。
- 先前 TOU 實測，這種做法是真值的 1.8–10.8 倍且不報錯。

**雲豹用法**：
~~~sql
yunbao.rollup(cs, NULL, 'error')    -- 帶桶範圍且不相鄰 → ERROR（預設）
yunbao.rollup(cs, NULL, 'bridge')   -- 舊行為：空隙裡的用電也算進去
yunbao.rollup(cs, NULL, 'skip')     -- 不跨空隙，只加各段自己的 delta；skipped_gaps() 記跳過次數
-- 每個時段實例一個帶桶狀態
SELECT schedule, meter_id, period, yunbao.delta(yunbao.rollup(cs, NULL, 'skip'))
FROM tou_state GROUP BY 1, 2, 3;
~~~
只有帶桶範圍（counter_agg 第 5 個參數）的狀態才判斷相鄰；沒有桶範圍的舊狀態維持 v0.2 接法（bridge）。'skip' 的已知誤差：每段只算第一筆到最後一筆，桶邊界到第一筆那一小段會漏；要精確就用邊界讀數（閉區間＋名目時間），或改用 counter_series_agg + bucket_usage（S3）。

**示範資料**：80 台乾淨電表，時段表 A／B／C，每個時段實例一個帶桶狀態，共 39,325 個。

**驗證**（T-C16）：
- 預設 rollup：800 組全部 ERROR not adjacent。
- 按月 rollup 的 bridge = v0.2 不帶桶 = 1,174,218.5／880,423.0／1,182,940.8，即真值的 **1.80×／10.80×／2.49×**（時段 A 的 half／half_sat／off）；整段一起 rollup 時跨月缺口也算進去，是 1.85×／14.06×／2.52×。
- skip：0.960／0.959／0.940 倍（只缺每實例邊界那一小段）；C 的離峰在月初跨月切開但實際相鄰，相鄰的本來就要接起來。
- 閉區間＋名目時間的 skip：邊界讀數齊全時 vs 真值最大誤差 0.0134／0.0093／0.0079 kWh。
- 手算三段桶（T-C15）：bridge 25、skip 15、skipped_gaps 1。
- 依據：T-C15、T-C16、T-C17；MANUAL_TODO 2、10、11。

**狀態**：草稿。

## S5　斷線補傳：把正常的補傳誤判成突波

**故事**：某台電表通訊中斷兩小時，恢復後把累積的用電一次補回。資料品管每天跑突波檢查，結果這筆補傳被標成「突波」，維運人員白跑一趟；真正的突波反而混在一堆誤報裡。

**問題與天真寫法的陷阱**：以相鄰兩筆的**絕對差值**判斷突波，間隔變長時差值自然變大。T-Q03：平常每 15 分 1 kWh，離線 2 小時後補回 8 kWh，delta 模式判成 1 個 spike。

**雲豹用法**（spike_mode 是聚合參數，只能用位置參數）：
~~~sql
yunbao.quality_agg(ts, value, max_gap interval, spike_threshold float8) → jsonb                     -- = 'delta'
yunbao.quality_agg(ts, value, max_gap interval, spike_threshold float8, spike_mode text) → jsonb    -- 'delta' | 'rate'
SELECT meter_id, yunbao.quality_agg(ts, kwh, '20 minutes', 200, 'rate') FROM m.reading_15m GROUP BY 1;
~~~
rate 模式用「差值 ÷ 時間間隔」，門檻單位是「值 ÷ 小時」（kWh 讀數就是 kW）。注意：DESIGN 8.4 與 T-Q03 的手算資料是「每筆讀數代表該區間用電」，而 m.reading_15m 是累計讀數；文章要先講清楚輸入是哪一種。

**示範資料**：手算兩組（離線補傳；真突波 13 kWh 與凹陷 0）；100 台電表。

**驗證**：
- 手算（T-Q03）：補傳那筆左側 7 ÷ 2 h = 3.5/h ≤ 20，rate 模式不判；真突波與凹陷兩種模式都判出 1／1。
- 電表（T-Q04）：delta 模式與 v0.2 相同（spikes 4、dips 6、unexplained 10）；rate 模式 vs 純 SQL 不一致 0；抄表間隔固定時兩種模式等價。
- 依據：T-Q01–T-Q04；MANUAL_TODO 9。

**狀態**：草稿。

## S6　換錶（或歸零）：換表空窗的用電不知道

**故事**：台電或物業派人換錶，舊錶拆下、新錶裝上，中間有一段時間沒有讀數；新錶從 0 或某個起始值開始跳。月底帳單如果把新舊讀數直接相減，會出現負值或離譜的數字。

**問題與天真寫法的陷阱**：
- 直接相減：換錶那一步是負的大數。
- reset 政策：把負差當成歸零，新錶起始值被當成用電（T-C12：26、72 號 +7.32／+2.11 kWh）。
- 就算知道換錶，換表空窗（1–3 小時）的實際用電也無從得知。

**雲豹用法**：
~~~sql
yunbao.counter_series_agg(ts timestamptz, value float8, policy text, epoch bigint) → counter_series_state
yunbao.bucket_usage(s, start, stop, width, max_gap DEFAULT NULL, on_gap DEFAULT 'interpolate')
   → TABLE(bucket_start, bucket_end, usage, readings, max_span_seconds, unknown_seconds, status)
-- epoch = 這筆讀數之前換過幾次表
SELECT meter_id, yunbao.counter_series_agg(ts, kwh, 'reset', ep) FROM r GROUP BY 1;
~~~
換表那一步不計用量；桶的 status 出現 'epoch_change'，unknown_seconds 是桶和換表步重疊的秒數；usage 照「算得出的部分」給，不是 NULL。status 優先順序：no_data > epoch_change > gap > partial > ok（v0.3 起 gap 在 partial 之前，v0.2 相反）。epoch 欄要由呼叫端準備（測試裡用 inject_log 的換表紀錄推算），雲豹不會自己判斷換表。

**示範資料**：10 台換表電表；手算 6 筆讀數（00:15 → 00:30 換表，00:45 → 02:00 斷 75 分）。

**驗證**：
- 手算（T-B08）：11 桶 11/11 相符，換表桶 usage 0、unknown_seconds 900。
- 電表（T-B09）：epoch_change 桶 100 = 純 SQL 100；unknown_seconds 合計 80,981 s = 純 SQL；Σusage = delta 最大差 0。
- 對真值（T-C12）：epoch 模式誤差 −0.15 ～ −5.39 kWh，就是換表空窗的用電，設計如此。
- 依據：T-C03、T-C12、T-B08、T-B09；MANUAL_TODO 4、12。

**狀態**：草稿。

## S7　斷線期間的需量：內插還是留空

**故事**：工廠的契約容量依 15 分鐘平均需量計費，超過要罰款。大樓停電或通訊中斷幾小時後，能源管理系統畫出 15 分鐘需量曲線，斷線那段被一條平平的線補起來，看起來像「那段時間一直用這麼多電」。

**問題與天真寫法的陷阱**：
- 15 分鐘桶內常常只有一筆讀數，delta 是 0，需量算不出來（先前實測）。
- 跨大缺口線性內插會把整段缺口平均分配，畫出來的需量是猜的；但計費對帳又需要總量守恆。兩種需求互相衝突。

**雲豹用法**：
~~~sql
yunbao.bucket_demand(s counter_series_state, start, stop, width interval DEFAULT '15 minutes',
                     max_gap interval DEFAULT NULL, on_gap text DEFAULT 'interpolate')
   → TABLE(bucket_start, bucket_end, demand, status)          -- demand = usage ÷ 寬度（小時）
yunbao.bucket_usage(s, start, stop, width, max_gap DEFAULT NULL, on_gap text DEFAULT 'interpolate')
yunbao.bucket_usage_ranges(s, buckets tstzrange[], max_gap DEFAULT NULL, on_gap text DEFAULT 'interpolate')
-- 畫圖：跨缺口的桶留空
SELECT * FROM yunbao.bucket_demand(s, '2026-10-16 00:00+08', '2026-12-15 00:15+08', '15 minutes', '20 minutes', 'null');
~~~
'interpolate'（預設）：總量守恆，計費對帳用。'null'：跨缺口的桶回 NULL，畫圖分析用，加總不再等於總用量。兩種模式 status 都標 'gap'（除非有更嚴重的 no_data／epoch_change）。on_gap 'null' 但沒給 max_gap → ERROR。

**示範資料**：100 台電表，15 分鐘格點 [2026-10-16 00:00, 2026-12-15 00:15)，max_gap 20 分；手算同 S6。

**驗證**（T-B10）：interpolate 合計 1,781,968.772 = delta；null 合計 1,752,108.507，少掉的 29,860.265 就是跨缺口桶的內插值；null 模式 NULL 桶 15,204 = 純 SQL 跨缺口 15,204，位置不同 0；demand 與 usage 同規則。15 分鐘需量 vs 真值（T-B07）：齊全區塊最大誤差 0.00399 kW。依據：T-B07、T-B08、T-B10、T-B08b；MANUAL_TODO 5、14。

**狀態**：草稿。

## S8　跨國工廠日報：臺北、柏林、紐約與日光節約

**故事**：集團在臺北、柏林、紐約都有廠，總部要一份「各廠當地每一天」的用電日報。三月和十一月，柏林、紐約的一天是 23 或 25 小時；如果用固定 24 小時切，日報會慢慢偏掉。

**問題與天真寫法的陷阱**：
- 用 '24 hours' 或 UTC 切日：DST 之後當地日的界線跑掉。
- 用 '1 hour' 看小時曲線：秋天重複的那一小時會被合成或拆成兩桶，要先知道規則。
- 自己寫時區換算，容易在轉換點附近出錯。

**雲豹用法**：
~~~sql
yunbao.time_bucket(width interval, ts timestamptz, origin timestamptz DEFAULT NULL, tz text DEFAULT NULL) → timestamptz
yunbao.time_bucket_rs(width interval, ts timestamptz, origin timestamptz DEFAULT NULL, tz text DEFAULT NULL) → timestamptz
yunbao.time_bucket_range(...)、yunbao.time_bucket_range_rs(...) → tstzrange
yunbao.yb_tz_transitions(tz text, from timestamptz, to timestamptz) → jsonb   -- 看某段時間的轉換與走哪條路
SELECT yunbao.time_bucket('1 day', ts, tz => 'Europe/Berlin') FROM ...;
~~~
規則：月、日照當地牆鐘（DST 日 23／25 小時）；純時間寬度（'1 hour'、'24 hours'）照絕對時間（D8 已決）。time_bucket（plpgsql）是預設與標準答案，time_bucket_rs 行為相同；效能還沒測（計畫在 PERF_PLAN_time_bucket.md，待討論）。

**示範資料**：手工時間點（DST 轉換日前後、紐約秋天重複的 01:30）；示範電表讀數（臺北時間，可在文章中假設各廠當地時區，屬情境設定）。

**驗證**：兩版逐筆相同：全年格點 254,214 組、DST 轉換點 541,476 次比較，不同 0（T-T05、T-T06）；vs date_trunc／date_bin 不同 0（T-T02）；紐約 DST 日 23h／25h（T-T03）；錯誤與 NULL 13/13 相同（T-T07）。依據：T-T01–T-T07；MANUAL_TODO 3、7、13。

**待決**：不存在的當地日（阿皮亞 2011-12-30）配非午夜 origin 時，兩版都回空範圍、time_bucket 回 NULL，是否可接受待謙哥決定。

**狀態**：草稿。

## S9　狀態看不懂：用 explain() 除錯

**故事**：工程師把日狀態存進表，隔天打開一看是一串 JSON，時間欄位是 845395228000000 這種大數字，不知道是哪一天，也不知道這個狀態有沒有帶桶範圍、有沒有跳過缺口。

**問題與天真寫法的陷阱**：狀態的時間是 PG 內部的 int8 微秒（自 2000-01-01 UTC 起算），無損、沒有時區問題，但人不容易讀；自己換算容易差一個時區或差一天。

**雲豹用法**：
~~~sql
yunbao.explain(counter_state) → jsonb
yunbao.explain(counter_series_state) → jsonb
yunbao.explain(series_state) → jsonb
SELECT yunbao.explain(cs) FROM daily_state WHERE meter_id = 1;
SELECT yunbao.explain(s) - 'points' FROM series_tbl;   -- 大狀態只看摘要
~~~
時間依 session TimeZone 顯示成 ISO 文字；只給人看，不能匯回。

**示範資料**：手算 3 筆讀數；一段 v0.2 格式（v1）的狀態文字。

**驗證**（T-E01）：explain 的時間等於 first_time()／last_time()，其他欄位等於 accessor；first_ts 在臺北顯示 "2026-10-15T07:20:28+08:00"，session 改 UTC 顯示 "2026-10-14T23:20:28+00:00"；v1 狀態可 explain。依據：T-E01、T-C09；MANUAL_TODO 8。

**狀態**：草稿。

---

## 2. 寫故事時注意到的設計缺口與不好用的 API（供討論）

1. **bucket_usage 家族名稱不一致**：格點版 bucket_usage 有 on_gap，範圍清單版卻要換成 bucket_usage_ranges 才能用 on_gap；bucket_usage(s, buckets, max_gap) 固定 'interpolate'。原因是 PG 多載解析（DESIGN 15.6），名稱待謙哥確認。
2. **聚合參數只能用位置參數**：snap、spike_mode、bucket、rollup 的 on_overlap／gap 都不能寫 name => value，例如 rollup(cs, NULL, 'skip') 中間要塞 NULL，讀者容易看不懂。手冊與文章都要解釋。
3. **換表需要呼叫端自己給 epoch**：雲豹不會從讀數判斷換表；quality_agg 能抓 unexplained 負差，但沒有從 quality 結果產生 epoch 的輔助函式。
4. **quality_agg 的輸入語意**：手算資料是「區間用電」，電表資料是「累計讀數」；兩者的突波意義不同，文件要寫清楚。
5. **'skip' 有邊界誤差**（0.94–0.96 倍），精確 TOU 仍要回到 bucket_usage；文章要說明兩條路的取捨。
6. **格點版 width 不能含月**，曆月要用 time_bucket_range 產生 tstzrange[]；S8 若要做「當地月報」會碰到這個轉接。
7. **沒有 TOU 時段表的輔助函式**：時段實例目前靠手寫 sched_rule 表產生，文章可以把它當成示範，但若常遇到可以考慮日後提供。
8. **explain(counter_series_state) 會列出全部讀數**，大狀態要記得 - 'points'。
9. **snap 格點以 UTC 絕對時間起算**：對 +5:30 這類時區的 15 分格點沒問題，但若有人想對齊「當地日」起點以外的格點（例如當地每天 00:05 起的格點）就不支援。
