BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 03_hand.sql : S1 hand-calculated small case (9 readings), out-of-tolerance, duplicates, conflicts, parameter errors, grid origin
CREATE TEMP TABLE h(t timestamptz, v float8) ON COMMIT DROP;
INSERT INTO h VALUES
 ('2026-01-01 10:00:00', 100.0),
 ('2026-01-01 10:14:58', 101.0),   -- 2 s early -> nearest grid 10:15
 ('2026-01-01 10:30:20', 103.0),
 ('2026-01-01 10:37:30', 103.5),   -- 7.5 min from both grids -> out of tolerance, kept
 ('2026-01-01 10:44:59', 104.0),
 ('2026-01-01 10:45:01', 104.0),   -- same slot, same value -> duplicate
 ('2026-01-01 11:00:05', 106.0),
 ('2026-01-01 11:15:30', 107.0),
 ('2026-01-01 11:30:00', 109.0);
SELECT 'S1-03 hand data' AS id, count(*) readings, string_agg(to_char(t, 'HH24:MI:SS') || '=' || v, '  ' ORDER BY t) readings_list FROM h;
-- naive on the hand data: 15-min group max-min on raw ts; lag attributed to the later reading's bucket
SELECT 'S1-03 naive 15min on hand data' AS id, b, string_agg(to_char(t, 'HH24:MI:SS'), ',' ORDER BY t) raw_ts_in_bucket, max(v) - min(v) maxmin
FROM (SELECT t, v, date_bin('15 minutes', t, timestamptz '2026-01-01 00:00+08') b FROM h) x GROUP BY b ORDER BY b;
SELECT 'S1-03 date_bin floor vs nearest' AS id, to_char(t, 'HH24:MI:SS') ts, to_char(date_bin('15 minutes', t, timestamptz '2026-01-01 00:00+08'), 'HH24:MI:SS') date_bin_floor FROM h ORDER BY t;
CREATE TEMP TABLE hs ON COMMIT DROP AS SELECT counter_series_agg(t, v, 'reset', NULL, '15 minutes', '2 minutes') s FROM h;
CREATE TEMP TABLE hr ON COMMIT DROP AS SELECT counter_series_agg(t, v) s FROM h;
SELECT 'S1-03 points after snap' AS id, string_agg(substr(p->>'ts', 12, 8) || '=' || (p->>'val')::float8, '  ' ORDER BY o) points
FROM hs, jsonb_array_elements(explain(s)->'points') WITH ORDINALITY x(p, o);
SELECT 'S1-03 snap counters' AS id, explain(s)->'snap' snap_info, snap_outliers(s), explain(s)->>'n' n FROM hs;
SELECT 'S1-03 15min usage: raw ts vs snap' AS id, a.bucket_start, round(b.usage::numeric, 6) raw_ts, round(a.usage::numeric, 6) snap, a.status snap_status
FROM hs CROSS JOIN LATERAL bucket_usage(hs.s, '2026-01-01 10:00', '2026-01-01 11:30', '15 minutes', '15 minutes') a
JOIN hr ON true CROSS JOIN LATERAL bucket_usage(hr.s, '2026-01-01 10:00', '2026-01-01 11:30', '15 minutes', '15 minutes') b
WHERE b.bucket_start = a.bucket_start ORDER BY 2;
SELECT 'S1-03 hourly usage' AS id, a.bucket_start, round(b.usage::numeric, 6) raw_ts, round(a.usage::numeric, 6) snap
FROM hs CROSS JOIN LATERAL bucket_usage(hs.s, '2026-01-01 10:00', '2026-01-01 11:30', '1 hour', '15 minutes') a
JOIN hr ON true CROSS JOIN LATERAL bucket_usage(hr.s, '2026-01-01 10:00', '2026-01-01 11:30', '1 hour', '15 minutes') b
WHERE b.bucket_start = a.bucket_start ORDER BY 2;
-- duplicates / conflicts in the same slot
SELECT 'S1-03 same slot, different values' AS id, t.err($q$SELECT yunbao.counter_series_agg(t, v, 'reset', NULL, '15 minutes', '2 minutes') FROM (VALUES ('2026-01-01 10:59:59'::timestamptz, 8::float8), ('2026-01-01 11:00:01', 9)) z(t, v)$q$) result;
SELECT 'S1-03 same slot, different values (detail)' AS id, t.err($q$SELECT yunbao.counter_series_agg(t, v, 'reset', NULL, '15 minutes', '2 minutes') FROM (VALUES ('2026-01-01 10:14:58'::timestamptz, 5::float8), ('2026-01-01 10:15:40', 5.2)) z(t, v)$q$) result;
SELECT 'S1-03 same raw ts, different values without snap' AS id, t.err($q$SELECT yunbao.counter_series_agg(t, v) FROM (VALUES ('2026-01-01 10:15:00'::timestamptz, 5::float8), ('2026-01-01 10:15:00', 5.2)) z(t, v)$q$) result;
SELECT 'S1-03 duplicate same raw ts same value without snap' AS id, (explain(counter_series_agg(t, v))->>'n') n FROM (VALUES ('2026-01-01 10:15:00'::timestamptz, 5::float8), ('2026-01-01 10:15:00', 5)) z(t, v);
-- parameter errors
SELECT 'S1-03 parameter errors' AS id, v.id2, t.err(v.q) result FROM (VALUES
 ('only snap given', $q$SELECT yunbao.counter_series_agg(t, 1, 'reset', NULL, '15 minutes', NULL) FROM (VALUES ('2026-01-01 10:00'::timestamptz)) z(t)$q$),
 ('only tolerance given', $q$SELECT yunbao.counter_series_agg(t, 1, 'reset', NULL, NULL, '2 minutes') FROM (VALUES ('2026-01-01 10:00'::timestamptz)) z(t)$q$),
 ('named argument snap =>', $q$SELECT yunbao.counter_series_agg(t, 1, 'reset', NULL, snap => '15 minutes', snap_tolerance => '2 minutes') FROM (VALUES ('2026-01-01 10:00'::timestamptz)) z(t)$q$)) v(id2, q);
-- grid origin: absolute time from 2000-01-01 00:00 UTC; a grid starting at 00:05 cannot be requested
CREATE TEMP TABLE g ON COMMIT DROP AS
SELECT z.t, counter_series_agg(z.t, 1, 'reset', NULL, '15 minutes', '5 minutes') s15, counter_series_agg(z.t, 1, 'reset', NULL, '5 minutes', '1 minute') s5
FROM (VALUES ('2026-01-01 00:05:10+08'::timestamptz), ('2026-01-01 00:20:03+08'), ('2026-01-01 10:14:58+05:30')) z(t) GROUP BY z.t;
SELECT 'S1-03 grid origin' AS id, to_char(g.t, 'YYYY-MM-DD HH24:MI:SSOF') ts,
  (SELECT string_agg(p->>'ts', ',') FROM jsonb_array_elements(explain(g.s15)->'points') p) snapped_15min_tol5,
  snap_outliers(g.s15) outliers_15min_tol5,
  (SELECT string_agg(p->>'ts', ',') FROM jsonb_array_elements(explain(g.s5)->'points') p) snapped_5min_tol1
FROM g ORDER BY g.t;
SELECT 'S1-03 snap has no origin parameter' AS id, p.proname, pg_get_function_arguments(p.oid) args FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'yunbao' AND p.proname IN ('counter_series_agg', 'yb_counter_series_trans_snap') ORDER BY 2;
COMMIT;
