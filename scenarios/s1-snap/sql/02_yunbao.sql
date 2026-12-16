BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 02_yunbao.sql : S1 Yunbao way: counter_series_agg with snap 15 min / tolerance 2 min, then bucket_usage (15 min / 1 hour / 1 day)
-- compared with generator truth, with nominal timestamps, and with bucket_usage on raw timestamps. 80 clean meters.
CREATE TEMP TABLE clean ON COMMIT DROP AS SELECT meter_id FROM m.mclass WHERE cls = 'clean';
CREATE TEMP TABLE r ON COMMIT DROP AS SELECT rd.meter_id, rd.ts, rd.nom, rd.r, rd.kwh FROM m.rd JOIN clean USING (meter_id);
ANALYZE r;
CREATE TEMP TABLE ss ON COMMIT DROP AS
SELECT meter_id, counter_series_agg(ts, kwh, 'reset', NULL, '15 minutes', '2 minutes') s_snap,
       counter_series_agg(nom, kwh) s_nom, counter_series_agg(ts, kwh) s_raw
FROM r GROUP BY 1;
SELECT 'S1-02 snap counters' AS id, count(*) meters, sum((explain(s_snap)->'snap'->>'snapped')::bigint) snapped,
  sum(snap_outliers(s_snap)) snap_outliers, sum((explain(s_snap)->'snap'->>'merged')::bigint) snap_merged,
  count(*) FILTER (WHERE explain(s_snap)->'points' <> explain(s_nom)->'points') meters_points_differ_from_nominal
FROM ss;
SELECT 'S1-02 explain snap of meter 1' AS id, explain(s_snap) - 'points' AS summary FROM ss WHERE meter_id = 1;
CREATE TEMP TABLE tru15 ON COMMIT DROP AS
SELECT k.meter_id, k.s, k.t0, k.e, (a.meter_id IS NOT NULL AND b.meter_id IS NOT NULL) AS bnd_ok
FROM m.truth_kw15 k JOIN clean USING (meter_id) LEFT JOIN r a ON a.meter_id = k.meter_id AND a.r = k.s LEFT JOIN r b ON b.meter_id = k.meter_id AND b.r = k.s + 1;
-- 15-minute buckets
CREATE TEMP TABLE b15 ON COMMIT DROP AS
SELECT ss.meter_id, x.bucket_start b, x.usage u_snap, x.status st_snap, y.usage u_nom, z.usage u_raw
FROM ss
CROSS JOIN LATERAL bucket_usage(ss.s_snap, '2026-10-16 00:00+08', '2026-12-15 00:00+08', '15 minutes', '15 minutes') x
CROSS JOIN LATERAL bucket_usage(ss.s_nom,  '2026-10-16 00:00+08', '2026-12-15 00:00+08', '15 minutes', '15 minutes') y
CROSS JOIN LATERAL bucket_usage(ss.s_raw,  '2026-10-16 00:00+08', '2026-12-15 00:00+08', '15 minutes', '20 minutes') z
WHERE y.bucket_start = x.bucket_start AND z.bucket_start = x.bucket_start;
SELECT 'S1-02 15min snap vs nominal' AS id, count(*) buckets, max(abs(u_snap - u_nom)) max_abs_diff FROM b15;
SELECT 'S1-02 15min vs truth' AS id, t.bnd_ok, count(*) buckets,
  max(abs(b.u_snap - t.e)) snap_max_abs_err, round(avg(abs(b.u_snap - t.e))::numeric, 6) snap_avg_abs_err,
  max(abs(b.u_raw - t.e)) raw_ts_max_abs_err, round(avg(abs(b.u_raw - t.e))::numeric, 6) raw_ts_avg_abs_err,
  round(sum(b.u_snap)::numeric, 3) snap_total, round(sum(t.e)::numeric, 3) truth_total
FROM b15 b JOIN tru15 t ON t.meter_id = b.meter_id AND t.t0 = b.b GROUP BY 2 ORDER BY 2 DESC;
SELECT 'S1-02 15min status' AS id, st_snap, count(*) FROM b15 GROUP BY 2 ORDER BY 2;
-- hourly buckets
CREATE TEMP TABLE bh ON COMMIT DROP AS
SELECT ss.meter_id, x.bucket_start b, x.usage u_snap, z.usage u_raw
FROM ss
CROSS JOIN LATERAL bucket_usage(ss.s_snap, '2026-10-16 00:00+08', '2026-12-15 00:00+08', '1 hour', '15 minutes') x
CROSS JOIN LATERAL bucket_usage(ss.s_raw,  '2026-10-16 00:00+08', '2026-12-15 00:00+08', '1 hour', '20 minutes') z
WHERE z.bucket_start = x.bucket_start;
CREATE TEMP TABLE th ON COMMIT DROP AS SELECT meter_id, date_trunc('hour', t0) b, sum(e) e, bool_and(bnd_ok) bnd_ok FROM tru15 GROUP BY 1, 2;
SELECT 'S1-02 hourly vs truth' AS id, t.bnd_ok, count(*) buckets,
  max(abs(b.u_snap - t.e)) snap_max_abs_err, round(avg(abs(b.u_snap - t.e))::numeric, 6) snap_avg_abs_err,
  max(abs(b.u_raw - t.e)) raw_ts_max_abs_err, round(avg(abs(b.u_raw - t.e))::numeric, 6) raw_ts_avg_abs_err
FROM bh b JOIN th t USING (meter_id, b) GROUP BY 2 ORDER BY 2 DESC;
-- daily buckets (width '1 day' = 24 h; Taipei has no DST)
CREATE TEMP TABLE bd ON COMMIT DROP AS
SELECT ss.meter_id, x.bucket_start b, x.usage u_snap, z.usage u_raw
FROM ss
CROSS JOIN LATERAL bucket_usage(ss.s_snap, '2026-10-16 00:00+08', '2026-12-15 00:00+08', '1 day', '15 minutes') x
CROSS JOIN LATERAL bucket_usage(ss.s_raw,  '2026-10-16 00:00+08', '2026-12-15 00:00+08', '1 day', '20 minutes') z
WHERE z.bucket_start = x.bucket_start;
CREATE TEMP TABLE td ON COMMIT DROP AS SELECT meter_id, date_trunc('day', t0) b, sum(e) e, bool_and(bnd_ok) bnd_ok FROM tru15 GROUP BY 1, 2;
SELECT 'S1-02 daily vs truth' AS id, t.bnd_ok, count(*) buckets,
  max(abs(b.u_snap - t.e)) snap_max_abs_err, round(avg(abs(b.u_snap - t.e))::numeric, 6) snap_avg_abs_err,
  max(abs(b.u_raw - t.e)) raw_ts_max_abs_err, round(avg(abs(b.u_raw - t.e))::numeric, 6) raw_ts_avg_abs_err
FROM bd b JOIN td t USING (meter_id, b) GROUP BY 2 ORDER BY 2 DESC;
-- totals: sum of snapped 15-min buckets per meter vs delta over nominal readings
SELECT 'S1-02 per meter sum' AS id, count(*) meters, round(sum(s.u)::numeric, 3) snap_total, max(abs(s.u - t.e)) max_diff_vs_truth_window
FROM (SELECT meter_id, sum(u_snap) u FROM b15 GROUP BY 1) s JOIN (SELECT meter_id, sum(e) e FROM tru15 GROUP BY 1) t USING (meter_id);
-- sample meter 1
SELECT 'S1-02 sample meter 1 15min' AS id, b.b, round(b.u_raw::numeric, 4) raw_ts, round(b.u_snap::numeric, 4) snap, round(t.e::numeric, 4) truth
FROM b15 b JOIN tru15 t ON t.meter_id = b.meter_id AND t.t0 = b.b WHERE b.meter_id = 1 ORDER BY b.b LIMIT 6;
COMMIT;
