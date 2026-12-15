# 雲豹使用手冊：待寫重點清單（討論時決定要寫進手冊的內容）

| # | 日期（臺北） | 主題 | 要說明的內容 | 來源 |
|---|---|---|---|---|
| 1 | 2026-12-16 06:53 | rollup 與重疊 | 預設 ERROR、on_overlap => 'skip_identical' 的用途（批次重跑重複插入）；精簡狀態只記頭尾，無法對部分重疊去重；需要任意重疊時改用 counter_series_agg + bucket_usage，附完整範例與錯誤訊息範例 | D5 |
| 2 | 2026-12-16 06:54 | rollup 與不相鄰狀態 | 情況 A（離線空隙，應接起來）與情況 B（自己濾掉時段，不能接）的差別；TOU 必須帶桶範圍或改用 bucket_usage；gap 參數三種模式與 skip 的邊界誤差；Toolkit 在這裡會多算 1.8–10.8 倍且不報錯 | D6 |
| 3 | 2026-12-16 06:57 | 夏令時間與小時桶 | 月、日照牆鐘，純時間寬度照絕對時間；秋天重複的一小時是兩個桶、春天少一個桶；要牆鐘切法用 ts AT TIME ZONE 'Europe/Berlin' 再切，附範例 | D8 |
| 4 | 2026-12-16 06:58 | bucket_usage 的 status | 五種 status 的意義與優先順序（no_data > epoch_change > gap > partial > ok）；換表那一步為何不計；unknown_seconds、readings、max_span_seconds 怎麼用來估算或剔除 | D9 |
| 5 | 2026-12-16 06:59 | 大缺口的兩種模式 | on_gap 'interpolate'（計費、對帳，總量守恆）與 'null'（畫圖、分析，避免把猜的值當真；加總不等於總用量）的使用時機；WHERE status = 'ok' 篩選 | D10 |
| 6 | 2026-12-16 07:01 | 時間戳對齊 | 為什麼要對齊（實測 2.43 kWh vs 0.001 kWh）；date_bin 往下取整的陷阱；snap 與 snap_tolerance 的用法、超出容許範圍與同格點衝突的處理 | D11 |
| 7 | 2026-12-16 07:02 | 兩版 time_bucket | time_bucket 與 time_bucket_rs 的選用表（預設 plpgsql，大量批次用 Rust）；兩版保證一致的方式 | D12 |
| 8 | 2026-12-16 07:29 | explain(state) | yunbao.explain(counter_state／counter_series_state／series_state) 回 jsonb，時間依 session TimeZone 顯示成 ISO 文字；只給人看、不能匯回；狀態本身仍是 int8 微秒（D3）；counter_series_state 會列出全部讀數，大狀態請用 - 'points' 只看摘要 | D3 |
| 9 | 2026-12-16 07:30 | spike_mode | quality_agg 第 5 個參數 spike_mode 'delta'（預設）| 'rate'；rate 的門檻單位是「值 ÷ 小時」（kWh 讀數就是 kW）；抄表間隔不固定（斷線補傳）時用 rate；間隔固定時兩者等價；聚合不支援具名參數，只能用位置參數；unexplained 會跟著 spike 判定改變 | D4 |
| 10 | 2026-12-16 07:35 | rollup 的兩個新參數 | rollup(state, on_overlap, gap)：on_overlap NULL／'error'（預設）| 'skip_identical'（批次重跑造成的完全相同狀態只算一次）；gap NULL／'error'（預設）| 'bridge'（舊行為，缺口內的用電算進去）| 'skip'（不算缺口，skipped_gaps 記次數）；聚合不能用具名參數，例：rollup(cs, NULL, 'skip')、rollup(cs, 'skip_identical', NULL)；只有帶桶範圍（counter_agg 第 5 個參數 tstzrange '[)'）的狀態才判斷相鄰 | D5、D6 |
| 11 | 2026-12-16 07:35 | TOU 分時段加總 | 每個時段實例一個帶桶狀態 → rollup(cs, NULL, 'skip') 才是「只算本時段」；以前的寫法（不帶桶）會把時段之間的用電也算進去，實測 1.8–14 倍；跨月切開但實際相鄰的實例會自動接起來；要完全等於真值需邊界讀數（閉區間名目時間）或改用 counter_series_agg + bucket_usage | D6 |
| 12 | 2026-12-16 07:37 | 換表的桶 | bucket_usage 新欄位 unknown_seconds（桶裡換表那一步的秒數，舊表最後一筆到新表第一筆之間的用電量無法得知）；status 優先順序 no_data > epoch_change > gap > partial > ok（v0.3 起 partial 又跨缺口的桶標 gap，v0.2 標 partial，升級時要提醒）；epoch_change 的桶 usage 只算得出的部分，不是 NULL | D9 |
