# time_bucket 效能測試計畫（只是計畫，尚未執行）

> 依 verification-test-scope：效能、空間、長時間、壓力測試必須先和謙哥討論後才執行。本文件只列計畫，**v0.3 開發期間沒有跑任何效能或計時測試**。v0.3 只做了功能驗證（Rust 版與 plpgsql 版逐筆相同，見 VERIFICATION_LOG T-T05–T-T07、T-X02）。

## 1. 要回答的問題
1. time_bucket_rs 比 plpgsql 版 time_bucket 快多少？差距隨資料量、寬度、時區怎麼變？
2. 三條路（無轉換的整數運算／有轉換查表＋危險區問 PG／不規則逐筆問 PG）各自的成本。
3. 快取（fn_extra，每個呼叫點、每個查詢一份）的效果：資料依時間排序 vs 亂序時，掃描次數與時間差多少。
4. 平行查詢下（每個 worker 各自一份快取）是否正常加速。
5. 和 PG 內建 date_trunc(unit, ts, tz)、date_bin 的差距（作為下限參考）。

## 2. 環境與原則
- rocky2，系統 PG 19（/usr/pgsql-19），測試庫 yunbao01；不改 postgresql.conf、不重啟、不設 shared_preload_libraries。
- 每次測試前記錄：PG 版本、yunbao .so 的 sha256、CPU、記憶體、shared_buffers、work_mem、max_parallel_workers_per_gather。
- 每個 SQL 腳本用 BEGIN; SET LOCAL statement_timeout; SET LOCAL temp_file_limit; … COMMIT;。
- 計時用 EXPLAIN (ANALYZE, TIMING OFF, SUMMARY ON) 的 Execution Time，或 \timing；每個案例先跑 1 次暖機（不記），再跑 5 次取中位數，結果立刻寫進 VERIFICATION_LOG 的效能表。
- 先確認輸出相同（count(*) FILTER (WHERE rs IS DISTINCT FROM plpgsql) = 0），再比時間。
- 磁碟剩餘 < 3G 就停。

## 3. 資料
| 代號 | 內容 | 列數 |
|---|---|---|
| P1 | m.reading_15m 的時間欄（真實電表 15 分資料） | 約 57 萬（10 台）到全部 |
| P2 | generate_series 2026 全年每 1 秒 | 31,536,000（分批，或先用每 10 秒 315 萬） |
| P3 | P2 的亂序版（ORDER BY md5(ts::text)） | 同上 |
| P4 | 1900–2100 每 1 小時（跨歷史 DST 與超過 200 年 → 不規則路線） | 約 175 萬 |

## 4. 案例矩陣
- 寬度：'15 minutes'、'1 hour'、'1 day'、'1 week'、'1 month'、'3 months'、'1 year'、'2 days 12 hours'
- 時區：Asia/Taipei（路線 1）、America/New_York、Europe/Berlin（路線 2）、Pacific/Apia、Africa/Casablanca（轉換多）、P4 的 America/New_York（路線 3）
- origin：NULL、給定
- 函數：time_bucket、time_bucket_rs、time_bucket_range、time_bucket_range_rs；參考：date_trunc(unit, ts, tz)、date_bin
- 形式：SELECT count(DISTINCT f(...))（避免輸出成本）；GROUP BY f(...) 的聚合查詢
- 平行：max_parallel_workers_per_gather = 0 與 4 各一次

## 5. 要記錄的數字
- 每案例：列數、執行時間中位數、每列微秒、rs ÷ plpgsql 倍數。
- yb_tz_transitions 對應範圍的 scanned_days、pg_offset_calls（說明每條路線問 PG 的次數）。
- 亂序 vs 排序：時間差。

## 6. 預估時間與風險
- P2 全量 3,150 萬列 × 8 寬度 × 6 時區 × 4 函數，plpgsql 版可能要數十分鐘以上；建議先用每 10 秒（315 萬列）跑一輪，結果出來再決定要不要全量。
- 只讀 yunbao01 的暫存表，不寫正式表；temp_file_limit 設 4GB。

## 7. 需要謙哥決定
1. 要不要跑、何時跑（建議離峰時段）。
2. 資料量上限（建議先 P1＋P2 每 10 秒版）。
3. 結果要不要寫進手冊的選用表（MANUAL_TODO 第 7 條）。
