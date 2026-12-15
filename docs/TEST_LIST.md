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

## 第二批（v0.2.0）

| ID | 測什麼 | 怎麼測（腳本） | 通過條件 |
|---|---|---|---|
| T-V01 | 安裝 0.2.0＋真值重建 | sql/20：重裝擴充；用產生器公式重建 m.truth_kw15 | 0.2.0；真值 vs truth_daily 差 0；乾淨電表讀數 vs 累計真值 ≤ 0.0005 |
| T-T01 | time_bucket 手算 | sql/21：臺北、紐約 DST、加爾各答、自訂 origin | 21 項全對 |
| T-T02 | 對 date_trunc／date_bin | sql/21：一年 14,123 個時間點 × 3 時區 × 6 寬度；15 分 vs date_bin | 不一致 0 |
| T-T03 | time_bucket_range | sql/21：DST 日 23h／25h、upper = 下一桶起點、ts 落在區間內 | 全對 |
| T-T04 | time_bucket 錯誤 | sql/21 | 混用、≤0、infinity、錯的時區都 ERROR；NULL → NULL |
| T-B01 | bucket_usage 格點手算 | sql/22 | 各桶 usage／status／readings = 手算；加總 = delta；空桶有值；需量 = usage÷0.25h |
| T-B02 | 政策與 epoch | sql/22 | reset {2,1,2}、ignore {2,0,2}、epoch 加總 9，各自等於 counter_agg 的 delta |
| T-B03 | 任意區間、錯誤、格式 | sql/22 | idx 照輸入順序；範圍外 → no_data；錯誤皆 ERROR；JSON 往返相等 |
| T-B04 | 加總 = 整段 delta（電表） | sql/23：100 台 × 3 模式，15 分格點涵蓋全部讀數 | 每台差 < 1e-6 |
| T-B05 | TOU 時段 A vs 純 SQL、vs 真值 | sql/23：80 台乾淨電表、204 個實例 | 實際 ts vs 純 SQL 方法 d < 1e-6；名目 ts、邊界讀數齊全 vs 真值 ≤ 0.001；每台加總 = delta |
| T-B06 | 空實例不會消失 | sql/23 | 列數 = 實例 × 電表，usage 無 NULL |
| T-B07 | 15 分鐘需量 | sql/23 | 前後讀數齊全的區塊 vs 真值 ≤ 0.005 kW；實際 ts vs 純 SQL < 1e-6 |
