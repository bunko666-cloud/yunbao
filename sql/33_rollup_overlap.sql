BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
\x off
-- 33_rollup_overlap.sql : T-C13 overlap error names both ranges, T-C14 on_overlap 'skip_identical' (batch rerun duplicates)
-- daily states with bucket ranges (local day), 100 meters, actual timestamps
CREATE TEMP TABLE ds ON COMMIT DROP AS
SELECT meter_id, time_bucket('1 day', ts) AS d, counter_agg(ts, kwh, 'reset', NULL, time_bucket_range('1 day', ts)) AS cs
FROM m.reading_15m GROUP BY meter_id, time_bucket('1 day', ts), time_bucket_range('1 day', ts);
SELECT 'daily states' AS id, count(*) states, count(DISTINCT meter_id) meters, min(d), max(d) FROM ds;
-- ===== T-C13 =====
CREATE TEMP TABLE ov ON COMMIT DROP AS
SELECT 'day' AS k, counter_agg(ts, kwh, 'reset', NULL, tstzrange('2026-10-20 00:00', '2026-10-21 00:00')) cs FROM m.reading_15m WHERE meter_id = 1 AND ts >= '2026-10-20' AND ts < '2026-10-21'
UNION ALL
SELECT 'noon to noon', counter_agg(ts, kwh, 'reset', NULL, tstzrange('2026-10-20 12:00', '2026-10-21 12:00')) FROM m.reading_15m WHERE meter_id = 1 AND ts >= '2026-10-20 12:00' AND ts < '2026-10-21 12:00'
UNION ALL
SELECT 'day, no bucket', counter_agg(ts, kwh) FROM m.reading_15m WHERE meter_id = 1 AND ts >= '2026-10-20' AND ts < '2026-10-21'
UNION ALL
SELECT 'noon to noon, no bucket', counter_agg(ts, kwh) FROM m.reading_15m WHERE meter_id = 1 AND ts >= '2026-10-20 12:00' AND ts < '2026-10-21 12:00';
SELECT 'T-C13 partial overlap (buckets)' AS id, t.err($q$SELECT yunbao.rollup(cs) FROM ov WHERE k IN ('day', 'noon to noon')$q$) AS result;
SELECT 'T-C13 partial overlap (no buckets)' AS id, t.err($q$SELECT yunbao.rollup(cs) FROM ov WHERE k IN ('day, no bucket', 'noon to noon, no bucket')$q$) AS result;
SELECT 'T-C13 partial overlap, skip_identical' AS id, t.err($q$SELECT yunbao.rollup(cs, 'skip_identical', NULL) FROM ov WHERE k IN ('day', 'noon to noon')$q$) AS result;
-- ===== T-C14 =====
-- batch rerun: all states of 2026-11-01 inserted again; meters 1-10 get 2026-11-02 three times
CREATE TEMP TABLE dup ON COMMIT DROP AS
SELECT meter_id, d, cs FROM ds
UNION ALL SELECT meter_id, d, cs FROM ds WHERE d = '2026-11-01'
UNION ALL SELECT meter_id, d, cs FROM ds WHERE d = '2026-11-02' AND meter_id <= 10
UNION ALL SELECT meter_id, d, cs FROM ds WHERE d = '2026-11-02' AND meter_id <= 10;
SELECT 'T-C14 duplicate rows' AS id, (SELECT count(*) FROM dup) - (SELECT count(*) FROM ds) AS extra_rows;
SELECT 'T-C14 default errors on the duplicate' AS id, t.err($q$SELECT yunbao.rollup(cs, NULL, 'bridge') FROM dup WHERE meter_id = 1$q$) AS result;
CREATE TEMP TABLE r14 ON COMMIT DROP AS
SELECT a.meter_id, a.r AS clean, b.r AS dedup, c.cs AS direct
FROM (SELECT meter_id, rollup(cs, NULL, 'bridge') r FROM ds GROUP BY 1) a
JOIN (SELECT meter_id, rollup(cs, 'skip_identical', 'bridge') r FROM dup GROUP BY 1) b USING (meter_id)
JOIN (SELECT meter_id, counter_agg(ts, kwh) cs FROM m.reading_15m GROUP BY 1) c USING (meter_id);
SELECT 'T-C14 skip_identical = no duplicates' AS id, count(*) meters, count(*) FILTER (WHERE clean::text <> dedup::text) text_differs,
  max(abs(delta(dedup) - delta(direct))) max_abs_diff_vs_direct_agg, count(*) FILTER (WHERE num_points(dedup) <> num_points(direct)) n_differs,
  round(sum(delta(dedup))::numeric, 3) total_delta
FROM r14;
SELECT 'T-C14 same range, different content' AS id, t.err($q$SELECT yunbao.rollup(cs, 'skip_identical', NULL) FROM (
   SELECT cs FROM ds WHERE meter_id = 1 AND d = '2026-11-01'
   UNION ALL SELECT yunbao.counter_agg(ts, kwh + 0.001, 'reset', NULL, yunbao.time_bucket_range('1 day', ts)) FROM m.reading_15m WHERE meter_id = 1 AND ts >= '2026-11-01' AND ts < '2026-11-02') z$q$) AS result;
SELECT 'T-C14 parallel' AS id, 'covered in sql/34 T-C17' AS note;
COMMIT;
