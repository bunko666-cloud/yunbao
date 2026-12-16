BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 04_plain_crosscheck.sql : S1 plain-SQL cross-check on all 100 meters
-- plain SQL: linear interpolation of the cumulative reading at every 15-min grid boundary, using NOMINAL timestamps (m.rd.nom);
--            step rule = policy 'reset': d >= 0 -> +d; d < 0 -> + new value (cumulative A), then interpolate A.
-- compared with: yunbao snap (raw ts + snap 15 min / tolerance 2 min) and yunbao on nominal ts.
CREATE TEMP TABLE ss ON COMMIT DROP AS
SELECT d.meter_id, counter_series_agg(d.ts, d.kwh, 'reset', NULL, '15 minutes', '2 minutes') s_snap, counter_series_agg(d.nom, d.kwh) s_nom
FROM m.rd d GROUP BY 1;
SELECT 'S1-04 snap counters (100 meters)' AS id, c.cls, count(*) meters, sum((explain(s_snap)->'snap'->>'snapped')::bigint) snapped,
  sum(snap_outliers(s_snap)) snap_outliers, sum((explain(s_snap)->'snap'->>'merged')::bigint) snap_merged,
  count(*) FILTER (WHERE explain(s_snap)->'points' <> explain(s_nom)->'points') meters_points_differ_from_nominal
FROM ss JOIN m.mclass c USING (meter_id) GROUP BY ROLLUP (c.cls) ORDER BY 2 NULLS LAST;
CREATE TEMP TABLE yb ON COMMIT DROP AS
SELECT ss.meter_id, a.bucket_start b, a.usage u_snap, b.usage u_nom
FROM ss
CROSS JOIN LATERAL bucket_usage(ss.s_snap, '2026-10-16 00:00+08', '2026-12-15 00:00+08', '15 minutes', '15 minutes') a
CROSS JOIN LATERAL bucket_usage(ss.s_nom,  '2026-10-16 00:00+08', '2026-12-15 00:00+08', '15 minutes', '15 minutes') b
WHERE b.bucket_start = a.bucket_start;
-- plain SQL: step rule of policy 'reset' (d >= 0 -> +d; d < 0 -> + new value), cumulative A at each reading, then
-- linear interpolation of A at every 15-min grid boundary on NOMINAL time (grid index r)
CREATE TEMP TABLE acc ON COMMIT DROP AS
SELECT meter_id, r, nom, kwh, lag(kwh) OVER w AS pk,
  CASE WHEN lag(kwh) OVER w IS NULL THEN 0 WHEN kwh >= lag(kwh) OVER w THEN kwh - lag(kwh) OVER w ELSE kwh END AS step,
  (kwh < lag(kwh) OVER w) AS is_drop
FROM m.rd WINDOW w AS (PARTITION BY meter_id ORDER BY r);
CREATE TEMP TABLE acc2 ON COMMIT DROP AS SELECT meter_id, r, sum(step) OVER (PARTITION BY meter_id ORDER BY r) AS a, is_drop FROM acc;
CREATE INDEX ON acc2 (meter_id, r);
ANALYZE acc2;
CREATE TEMP TABLE bnd ON COMMIT DROP AS SELECT g AS s, timestamptz '2026-10-16 00:00+08' + g * interval '15 minutes' AS t FROM generate_series(0, 5760) g;
CREATE TEMP TABLE pv ON COMMIT DROP AS
SELECT m.meter_id, b.s, b.t,
  CASE WHEN p.r IS NULL THEN NULL
       WHEN p.r = b.s OR n.r IS NULL THEN p.a
       ELSE p.a + (n.a - p.a) * (b.s - p.r)::float8 / (n.r - p.r)::float8 END AS u,
  (n.r IS NOT NULL AND p.r <> b.s AND n.is_drop) AS reset_step
FROM (SELECT DISTINCT meter_id FROM m.rd) m CROSS JOIN bnd b
LEFT JOIN LATERAL (SELECT r, a FROM acc2 WHERE meter_id = m.meter_id AND r <= b.s ORDER BY r DESC LIMIT 1) p ON true
LEFT JOIN LATERAL (SELECT r, a, is_drop FROM acc2 WHERE meter_id = m.meter_id AND r > b.s ORDER BY r LIMIT 1) n ON true;
CREATE TEMP TABLE plain ON COMMIT DROP AS
SELECT a.meter_id, a.t b, c.u - a.u AS u_plain, (coalesce(a.reset_step, false) OR coalesce(c.reset_step, false)) AS reset_in_bucket, (a.u IS NULL OR c.u IS NULL) AS no_data
FROM pv a JOIN pv c ON c.meter_id = a.meter_id AND c.s = a.s + 1 WHERE a.s < 5760;
SELECT 'S1-04 rows' AS id, (SELECT count(*) FROM yb) yb_rows, count(*) plain_rows, count(*) FILTER (WHERE reset_in_bucket) plain_reset_buckets, count(*) FILTER (WHERE no_data) plain_no_data FROM plain;
SELECT 'S1-04 yunbao snap vs plain SQL (nominal interpolation)' AS id, c.cls, count(*) buckets,
  count(*) FILTER (WHERE y.u_snap IS NULL AND p.u_plain IS NULL) both_null,
  count(*) FILTER (WHERE (y.u_snap IS NULL) <> (p.u_plain IS NULL)) null_mismatch,
  max(abs(y.u_snap - p.u_plain)) max_abs_diff, count(*) FILTER (WHERE abs(y.u_snap - p.u_plain) > 1e-9) differ_gt_1e9,
  max(abs(y.u_nom - p.u_plain)) nom_max_abs_diff
FROM yb y JOIN plain p USING (meter_id, b) JOIN m.mclass c USING (meter_id) GROUP BY ROLLUP (c.cls) ORDER BY 2 NULLS LAST;
SELECT 'S1-04 reset buckets only' AS id, count(*) buckets, max(abs(y.u_snap - p.u_plain)) max_abs_diff
FROM yb y JOIN plain p USING (meter_id, b) WHERE p.reset_in_bucket;
COMMIT;
