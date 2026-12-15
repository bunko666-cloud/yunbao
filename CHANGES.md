# CHANGES.md — yunbao (雲豹) v0.1 prototype on rocky2 (2026-12-16, 臺北時間)
格式：變更 | 舊值 | 新值 | 復原方式

1. 建立專案目錄 /rustboy/2026/12/16/yunbao/（tmp/ logs/ results/ docs/ sql/ yunbao/） | 無 | 新目錄 | 整個目錄可移除（日終整理時決定）
2. cargo pgrx new yunbao → yunbao/（crate）；cargo build、cargo pgrx package 產生 yunbao/target/（可重建） | 無 | target/ | 刪 target/ 即可（可重建）
   重用既有 ~/.cargo、cargo-pgrx 0.19.5、~/.pgrx/config.toml（pg19 → /usr/pgsql-19/bin/pg_config），未重新 init、未改設定。
3. 02:39 sudo cp 進系統 PG 19 | 舊：無這 3 個檔（logs/03_install_before.txt） | 新：/usr/pgsql-19/lib/yunbao.so（1.6 MB, lib_t）、/usr/pgsql-19/share/extension/yunbao.control、yunbao--0.1.0.sql（logs/03_install_after.txt 含 sha256） | 復原：先 DROP EXTENSION／dropdb yunbao01，再 sudo rm 這 3 個檔。未改 postgresql.conf、未設 shared_preload_libraries、未重啟。
4. 02:40 從 tstk01 唯讀匯出電表資料到 tmp/m_*.csv（約 1.22M 列）；tstk01 未寫入 | 無 | tmp/m_*.csv | 日終整理時刪除
5. 02:40 createdb yunbao01（測試用） | 無 | db yunbao01 | dropdb yunbao01
6. 02:45 yunbao01 內的測試物件：schema m（電表資料複本）、schema t（t.err 測試輔助函式、t.daily_state 6,083 列，平行測試用的一般表） | 無 | 只在 yunbao01 | dropdb yunbao01 一次清掉
7. 02:47 cargo pgrx test pg19 嘗試一次：安裝到系統目錄失敗（Permission denied），沒有改到系統檔案（yunbao.so sha256 不變），只在 yunbao/target/ 多出測試建置。磁碟 / 剩餘空間從 13G 降到 9.7G（主要是 target/ 的 dev、release、test 三套建置，都可以重建） | 復原：刪掉 yunbao/target/

## 第二批（v0.2.0，2026-12-16 02:49 起，臺北時間）
8. 02:49 git init（本機版本紀錄，branch main；repo 自己的 user.name=RustBoy、user.email=rustboy@localhost，沒有改 global 設定）；.gitignore 排除 yunbao/target/、tmp/。沒有 remote，沒有 push | 無 | /rustboy/2026/12/16/yunbao/.git（約 364K） | 刪掉 .git 目錄即可
9. 02:50 從 tstk01 唯讀匯出 zero_iv 與 h() 的定義到 tmp/（sql/03） | 無 | tmp/m_zero_iv.csv、tmp/m_h_def.txt | 日終整理
10. 02:53 sudo cp v0.2.0 到系統 PG 19：yunbao.so 換新、control 的 default_version 從 0.1.0 改成 0.2.0、新增 yunbao--0.2.0.sql（0.1.0 的 sql 留著） | 舊：yunbao.so sha256 27905d1c…ae909、default_version 0.1.0 | 新：見 logs/06_install_v02_after.txt（最後一次 de5307ae…c4c5b） | 還原：cp 回 v0.1 的建置（git d74389f 可以重建）或 DROP EXTENSION 後 sudo rm 檔案
11. 02:53 第一次 sql/20 因為 lib.rs 的 $$ 被我的編輯程式改成 $ 而失敗，整筆交易 ROLLBACK（沒有留下任何變更），輸出留在 tmp/20_v1_dollar_quote_bug.out；修正後重建並重新安裝 .so
12. 02:55 yunbao01：DROP TABLE t.daily_state（我自己的測試表）；DROP EXTENSION yunbao + CREATE EXTENSION yunbao VERSION '0.2.0'（還沒發佈，所以沒有寫升級腳本）；新增 m.zero_iv、m.h()、m.truth_kw15（576,000 列，產生器真值）、m.rd（讀數＋名目時間）、m.mclass | 只在 yunbao01 | dropdb yunbao01
13. 06:50 D1 已決：新增 LICENSE（PostgreSQL License 全文，版權人 bunko666-cloud）；DESIGN.md 第 28、159 行改成已決；Cargo.toml 原本就是 license = "PostgreSQL"，不用改 | 舊：無 LICENSE | 新：LICENSE | 還原：git revert 這個 commit
14. 06:52 D2 已決：維持 schema yunbao、不加前綴；DESIGN.md 第 160 行改成已決；程式不用改 | 還原：git revert
15. 06:56 D3 已決：狀態時間維持 int8 微秒；DESIGN.md 第 161 行改成已決；程式不用改 | 還原：git revert
16. 06:58 D4 已決：quality_agg 預設不變，新增 spike_mode 'delta'|'rate'（待實作）；DESIGN.md 第 162 行改成已決 | 還原：git revert
17. 07:00 D5 已決：rollup 預設 ERROR＋on_overlap 'error'|'skip_identical'（待實作）；新增 docs/MANUAL_TODO.md 記手冊要寫的重點 | 還原：git revert
18. 07:02 D6 已決：桶範圍＋gap 'error'|'bridge'|'skip'，狀態 v2（待實作）；MANUAL_TODO 第 2 條 | 還原：git revert
19. 07:05 D7 已決：cargo pgrx init --pg19 download（pgrx 自管 PG 19，裝在 ~/.pgrx/19.x/，自己的連接埠）| 舊：~/.pgrx/config.toml 只有 pg19 = "/usr/pgsql-19/bin/pg_config"（備份 tmp/pgrx_config.toml.before_D7、logs/07_pgrx_before.txt）| 新：config.toml 的 pg19 會改指向 pgrx 自管的 pg_config；之後安裝到系統 PG 要明確用 cargo pgrx package --pg-config /usr/pgsql-19/bin/pg_config | 還原：cp tmp/pgrx_config.toml.before_D7 ~/.pgrx/config.toml，刪掉 ~/.pgrx/19.x 目錄。不碰系統 /usr/pgsql-19、不碰 yunbao01
20. 07:08 D8 已決：維持絕對時間、不改程式；MANUAL_TODO 第 3 條 | 還原：git revert
21. 07:11 D9 已決：status 'epoch_change'＋unknown_seconds（待實作）；MANUAL_TODO 第 4 條 | 還原：git revert
22. 07:14 D10 已決：on_gap 'interpolate'|'null'（待實作）；MANUAL_TODO 第 5 條 | 還原：git revert
23. 07:17 D11 已決：snap／snap_tolerance（待實作）；MANUAL_TODO 第 6 條；VERIFICATION_LOG 記 cargo pgrx test 2 passed | 還原：git revert
24. 07:24 D12 已決：兩版並存（待實作）；MANUAL_TODO 第 7 條 | 還原：git revert


## 第三批（v0.3.0，2026-12-16 07:30 起，臺北時間；謙哥 07:07 核准）
25. 07:26 cargo pgrx test pg19（v0.3，11 個 #[pg_test]）在 pgrx 自管 PG 19.0（~/.pgrx/19.0，自己的連接埠、暫存叢集）跑兩次：第 1 次 9 過 2 敗（測試斷言寫錯時區，不是程式錯；log logs/09_pgrx_test_v03_try1.log），第 2 次 11 過（logs/09_pgrx_test_v03_try2.log）。沒有碰系統 /usr/pgsql-19、沒有碰 yunbao01 | 舊：無 | 新：只在 yunbao/target/ 多出測試建置（可重建） | 還原：不需要
26. 07:28 sudo 安裝 v0.3.0 到系統 PG 19（.so 先 cp 成 yunbao.so.new 再 mv，避免覆寫正在被載入的檔案；control 的 default_version 0.2.0 → 0.3.0；新增 yunbao--0.3.0.sql；0.1.0、0.2.0 的 sql 留著） | 舊：yunbao.so sha256 de5307ae…c4c5b、default_version 0.2.0（logs/10_install_v03_before.txt） | 新：yunbao.so 7b10c2b4…f8c85、yunbao--0.3.0.sql 6f9f6d0e…a1148（logs/10_install_v03_after.txt） | 還原：git 1f705b7 之前的 cb41c69 可重建 0.2.0（cargo pgrx package --pg-config /usr/pgsql-19/bin/pg_config）後 cp 回去，或 DROP EXTENSION 後 sudo rm 0.3.0 檔案並把 control 改回 0.2.0。未改 postgresql.conf、未設 shared_preload_libraries、未重啟
27. 07:46 修正 bucket_usage 多載不唯一（tstzrange[] 版維持 3 個參數，on_gap 移到新函數 bucket_usage_ranges），cargo pgrx test 12 過（logs/11_pgrx_test_v03_fix_ranges.log），重新 package 後 sudo 安裝到系統 PG 19（.so 先 cp 成 .new 再 mv；control 不變，仍 default_version 0.3.0） | 舊：yunbao.so 7b10c2b4…f8c85、yunbao--0.3.0.sql 6f9f6d0e…a1148（logs/13_install_v03_fix_before.txt） | 新：yunbao.so c2bc6c08…424fb、yunbao--0.3.0.sql a6e301f9…875b0（logs/13_install_v03_fix_after.txt） | 還原：git checkout e75001b 重建 package 後同法 cp 回去，再在 yunbao01 DROP／CREATE EXTENSION。未改 postgresql.conf、未設 shared_preload_libraries、未重啟
28. 07:46 yunbao01：DROP EXTENSION yunbao + CREATE EXTENSION yunbao VERSION '0.3.0'（同版本號重裝，還沒發佈；沒有表用到 yunbao 型別，檢查 = 0；sql/30b） | 只在 yunbao01 | 還原：同上
29. 07:53 第 2 次修正（time_bucket_rs：空桶回 NULL、無限 origin 由 PG 丟錯；spike_mode／snap／bucket 不一致與 snap 同值不同 epoch 的訊息），cargo pgrx test 12 過（logs/14_pgrx_test_v03_fix_msgs.log），重新 package 後 sudo 安裝（.so 先 cp 成 .new 再 mv；control 不變） | 舊：yunbao.so c2bc6c08…424fb、yunbao--0.3.0.sql a6e301f9…875b0（logs/16_install_v03_fix2_before.txt） | 新：yunbao.so 60f9c9d1…3c87f、yunbao--0.3.0.sql cc801996…605a6e（logs/16_install_v03_fix2_after.txt） | 還原：git checkout c708633 重建 package 後同法 cp 回去，再在 yunbao01 DROP／CREATE EXTENSION。未改 postgresql.conf、未設 shared_preload_libraries、未重啟
30. 07:53 yunbao01：DROP EXTENSION yunbao + CREATE EXTENSION yunbao VERSION '0.3.0'（sql/30c；沒有表用到 yunbao 型別） | 只在 yunbao01 | 還原：同上
