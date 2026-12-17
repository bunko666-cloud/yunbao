BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL TimeZone = 'Asia/Taipei';

-- Scenario A: Smart lighting controller (cumulative Wh), wireless out-of-order,
-- reboot reset (epoch change vs policy reset), external power outage gap.
CREATE TEMP TABLE lamp_cum (ts timestamptz, wh float8, boot_id bigint);
INSERT INTO lamp_cum VALUES
  -- deliberately out-of-order arrival
  ('2026-12-17 03:30+08', 25,  2),   -- after power outage reboot (boot_id=2)
  ('2026-12-17 00:30+08', 175, 1),
  ('2026-12-17 04:00+08', 50,  2),
  ('2026-12-17 00:00+08', 100, 1),
  ('2026-12-17 03:00+08', 0,   2),   -- rebooted at 03:00 starting from 0 Wh
  ('2026-12-17 01:00+08', 275, 1);

-- 1) counter_agg with epoch = boot_id:
--    boot 1: 100 -> 175 -> 275 = 175 Wh
--    boot 1 -> boot 2 (01:00..03:00 outage + reboot): epoch_change, usage 0 (honest unknown)
--    boot 2: 0 -> 25 -> 50 = 50 Wh
--    total = 225 Wh, epoch_changes = 1, drops = 0
SELECT 'lamp_cum_epoch' AS case_name,
       yunbao.delta(cs) AS delta_wh,
       yunbao.epoch_changes(cs) AS epoch_changes,
       yunbao.drops(cs) AS drops
FROM (SELECT yunbao.counter_agg(ts, wh, 'reset', boot_id) AS cs FROM lamp_cum) q;

-- 2) bucket_usage with max_gap = 45 minutes, on_gap = 'null'
SELECT to_char(b.bucket_start AT TIME ZONE 'Asia/Taipei', 'HH24:MI') AS b_start,
       to_char(b.bucket_end   AT TIME ZONE 'Asia/Taipei', 'HH24:MI') AS b_end,
       b.usage, b.readings, b.unknown_seconds, b.status
FROM (SELECT yunbao.counter_series_agg(ts, wh, 'reset', boot_id) AS s FROM lamp_cum) q,
     LATERAL yunbao.bucket_usage(q.s, '2026-12-17 00:00+08', '2026-12-17 04:00+08',
                                 '1 hour', '45 minutes', 'null') b;

-- Scenario B: Smart lighting controller (instantaneous power W, non-cumulative),
-- wireless out-of-order + 2h external power outage (01:00..03:00)
CREATE TEMP TABLE lamp_watts (ts timestamptz, watts float8);
INSERT INTO lamp_watts VALUES
  ('2026-12-17 03:30+08', 50),
  ('2026-12-17 00:30+08', 200),
  ('2026-12-17 04:00+08', 50),
  ('2026-12-17 00:00+08', 100),
  ('2026-12-17 03:00+08', 50),
  ('2026-12-17 01:00+08', 200);

SELECT 'lamp_watts_summary' AS case_name,
       yunbao.integral(s, 'linear', '45 minutes', '1 hour') AS linear_wh,
       yunbao.time_weighted_avg(s, 'linear', '45 minutes') AS linear_avg_w,
       yunbao.integral(s, 'locf', '45 minutes', '1 hour') AS locf_wh,
       yunbao.time_weighted_avg(s, 'locf', '45 minutes') AS locf_avg_w
FROM (SELECT yunbao.series_agg(ts, watts) AS s FROM lamp_watts) q;

SELECT to_char(b.bucket_start AT TIME ZONE 'Asia/Taipei', 'HH24:MI') AS b_start,
       to_char(b.bucket_end   AT TIME ZONE 'Asia/Taipei', 'HH24:MI') AS b_end,
       b.integral AS wh, b.covered_seconds, b.gap_seconds, b.status
FROM (SELECT yunbao.series_agg(ts, watts) AS s FROM lamp_watts) q,
     LATERAL yunbao.bucket_integral(q.s, '2026-12-17 00:00+08', '2026-12-17 04:00+08',
                                    '1 hour', 'linear', '45 minutes', '1 hour') b;

-- Scenario C: 32-bit NIC packet counter wrap (rollover_max = 4294967295, step = 1)
-- Out-of-order + wrap + reboot drop (not near max)
CREATE TEMP TABLE nic_pkts (ts timestamptz, rx_pkts float8);
INSERT INTO nic_pkts VALUES
  ('2026-12-17 00:03+08', 500),           -- wrapped from 4294966800 -> 500: (4294967295 - 4294966800) + 1 + 500 = 996
  ('2026-12-17 00:01+08', 4294966000),
  ('2026-12-17 00:04+08', 1200),          -- +700
  ('2026-12-17 00:02+08', 4294966800),    -- +800
  ('2026-12-17 00:05+08', 300);           -- reboot drop (1200 -> 300, NOT near 2^32-1): reset adds 300, drops=1

-- Expected total: 800 + 996 + 700 + 300 = 2796, rollover_count = 1, drops = 1
SELECT 'nic_32bit_wrap' AS case_name,
       yunbao.delta(cs) AS total_pkts,
       yunbao.rollover_count(cs) AS wraps,
       yunbao.drops(cs) AS non_wrap_drops
FROM (
  SELECT yunbao.counter_agg(ts, rx_pkts, 'reset', NULL, NULL,
                            4294967295, 1, 100000, 100000) AS cs
  FROM nic_pkts
) q;

COMMIT;
