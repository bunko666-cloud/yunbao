# 雲豹 yunbao v0.1 測試清單（TEST_LIST）

> 每項寫好「測什麼、怎麼測、怎樣算通過」。只在功能改變時更新相關列。結果記在 VERIFICATION_LOG.md。
> 環境：rocky2，Rocky Linux 10.3 x86_64，PostgreSQL 19.0；測試資料庫 yunbao01（電表資料由 tstk01 唯讀匯出後載入 schema m）。全部是功能驗證，不量效能。

| ID | 測什麼 | 怎麼測（腳本） | 通過條件 |
|---|---|---|---|
| T-I01 | 安裝 | sql/10_install.sql：CREATE EXTENSION yunbao；列出 schema yunbao 物件 | 版本 0.1.0；聚合 8 個（counter_agg×3、rollup、series_agg、quality_agg、arg_max、arg_min）；型別 counter_state、series_state |
| T-C01 | counter reset 手算 | 11_counter_hand：10,12,1,3（每 15 分） | delta=5、drops=1、num_points=4 |
| T-C02 | counter ignore 手算 | 同上 policy 'ignore' | delta=4、drops=1 |
| T-C03 | 換表 epoch | 100,105(epoch 1) → 0,4(epoch 2)；100,105 → 7.5,10 | delta=9、epoch_changes=1、drops=0；第二例 delta=7.5 |
| T-C04 | 順序無關、重複 | 亂序輸入、完全相同的重複列、同 ts 不同值 | 結果與排序後相同；重複只算一次；衝突 → ERROR |
| T-C05 | rollup ＝ 直接聚合（手算） | 4 點拆兩段各聚合再 rollup | 與直接聚合 delta、n、drops 相同；共用邊界點（同值）n 少 1 |
| T-C06 | rollup 錯誤 | 重疊兩段；policy 不同 | 兩者都 ERROR，訊息準確 |
| T-C07 | rate | 0 → 3600 跨 1 小時；單點 | rate=1.0；單點 rate=NULL、delta=0 |
| T-C08 | NULL／非有限值 | NULL 列、全 NULL、NaN、reset 下負值、未知 policy | NULL 略過；全 NULL → NULL；其餘 ERROR |
| T-C09 | 公開狀態格式 | cs::text 再 ::yunbao.counter_state | 往返相等；JSON 含 "v":1 |
| T-C10 | 電表 100 台 vs 純 SQL | 12_counter_meter：lag() 純 SQL 實作同規則（reset、ignore、epoch） | 100 台三種模式差異最大值 < 1e-6；drops／epoch_changes 完全相同 |
| T-C11 | 電表日狀態 rollup | 每台每日 counter_state → rollup vs 整段直接聚合 | 100 台 delta 最大差 < 1e-6、n 相同 |
| T-C12 | 換表 epoch vs 真值 | 10 台換表電表：epoch 模式 vs truth_daily 合計 | 記錄誤差（預期只差換表空窗的用電，屬設計如此） |
| T-P01 | 平行聚合 | 13_parallel：強制平行（parallel_*_cost=0）EXPLAIN 出現 Partial Aggregate；結果 vs 關閉平行 | counter_agg、rollup、quality_agg 結果完全相同 |
| T-A01 | arg_max/arg_min 手算 | 14_argmax_hand：基本、平手、NULL、text/timestamptz、int+numeric（anycompatible）、json → ERROR | 平手取較小 arg；NULL 略過；全 NULL → NULL；json ERROR |
| T-A02 | arg_max/arg_min 電表 | 15_argmax_meter：power_sample 每台 arg_max(ts,kw) vs DISTINCT ON (kw DESC, ts ASC) | 100 台不一致 = 0（max 與 min 各一次） |
| T-R01 | resample 手算 | 16_resample_hand：00:00=0、00:10=10、00:40=40；格點 15 分 [00:00, 01:00) | 見腳本內 expected 欄，全部 ok |
| T-R02 | resample 電表 vs 純 SQL | 17_resample_meter：meter 1 兩天 power_sample，5 分格點，locf／linear，max_stale 30 分 | 576 格點 × 2 方法：NULL 位置一致、數值差最大 < 1e-9 |
| T-R03 | resample 錯誤 | 月份 step、step 0、未知 method | 都 ERROR |
| T-Q01 | quality 手算 | 18_quality_hand：含重複、衝突、缺口、突波、凹陷、重置 | jsonb 各鍵 = 手算值 |
| T-Q02 | quality 電表 | 19_quality_meter：max_gap 20 分、thr 50 kWh；vs 純 SQL 同規則；vs inject_log | gaps、spikes、dips、unexplained 與純 SQL 完全相同；spikes=4、dips=6、unexplained=10 對上注入事件 |
| T-X01 | cargo pgrx test | cargo pgrx test pg19（2 個 #[pg_test]） | 可行就跑一次；不可行記原因 |
