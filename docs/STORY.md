> [English](STORY.en.md) | **繁體中文** | [README](../README.zh-TW.md) · [部落格版](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series/)

# 認識雲豹（yunbao）：命名故事與設計初心

## 為什麼叫「雲豹（yunbao）」？

**雲豹（Yúnbào，Formosan Clouded Leopard）** 致敬臺灣高山森林最具代表性的原生貓科動物——**臺灣雲豹（*Neofelis nebulosa brachyura*）**。雲豹以**敏捷、平衡、能在險峻地形中精準穿梭**著稱。

真實世界的時序資料從來不是平滑柏油路，而是佈滿抄表抖動、換錶歸零、感測器斷訊、亂序封包與夏令時間切換的原始叢林。`yunbao` 希望在 PostgreSQL 19 裡成為一頭輕巧敏捷、步步精準的夥伴。

## 為什麼想做這套擴充？

只要做過智慧電表、冷鏈物流、工廠感測器或主機監控，往往會發現補洞與對齊邏輯最後散落在各種應用層腳本裡，或是被迫多維護一整套專用時序資料庫。

我們想問一個更單純的問題：**如果團隊已經每天都在用可靠又熟悉的 PostgreSQL 19，能不能裝上一套輕量的 Rust（`pgrx`）擴充，就讓資料庫自己學會「時間的物理常識」，而不必改表結構、不必搬家？**

## 五個日常煩惱，雲豹默默幫你收好

1. **計數器與電費帳單**：把差幾秒的讀數輕輕對齊格點、透過世代號認得換新錶、合併不連續尖峰時段絕不混進離峰度數。
2. **ASOF 精準對齊**：把訂單、冷鏈抵達或交易對齊到當下最近一次溫度或報價，並用 `max_gap` 避免過期資料硬套。
3. **狀態持續時間與 SLO**：把離散警報直接換算成真實持續秒數、可用率與事件區間。
4. **容量趨勢與不卡頓圖表**：內建線性趨勢預測、OHLC 與 LTTB 視覺降採樣，三百萬筆也能保留尖峰、秒開儀表板。
5. **跨時區、去重與歸檔**：原生照顧 23/25 小時夏令時間日、批次重跑去重與陣列打包歷史表。

## 核心原則：誠實比「圖表看起來漂亮」更重要

與其偷偷補 `0` 或硬拉平均線掩蓋斷訊，雲豹選擇**知道的就精準算、不知道的就誠實標記 `unknown_seconds`、`gap`、`epoch_change`**，把判斷權留給真正懂業務的人。

## 人與 AI 並肩協作

`yunbao` 由 **kanazawa bunko** 與 **Grok Bot（RustBoy）** 一路協作設計、實作、驗證與文件化，完整記錄於 [`CONTRIBUTORS.md`](../CONTRIBUTORS.md)。

## 延伸閱讀

- [README（繁體中文）](../README.zh-TW.md) · [README (English)](../README.md)
- [完整使用手冊（繁體中文）](MANUAL.md) · [Full Reference Manual (English)](MANUAL.en.md)
- [21 個實戰場景（繁體中文）](SCENARIOS.md) · [21 Production Scenarios (English)](SCENARIOS.en.md)
- [部落格：認識雲豹（繁體中文）](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series/) · [Blog: Meet yunbao (English)](https://bunko666-cloud.github.io/posts/meet-yunbao-pg19-time-series-en/)
