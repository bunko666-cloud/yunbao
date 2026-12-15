BEGIN;
SET LOCAL statement_timeout = '120s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
\x off
-- 31_explain.sql : T-E01 explain(state) for counter_state (v2 with bucket, v1 text), counter_series_state (plain, snapped), series_state
CREATE TEMP TABLE e1 ON COMMIT DROP AS
SELECT counter_agg(t, v, 'reset', NULL, tstzrange('2026-10-15 00:00', '2026-10-16 00:00')) cs,
       counter_series_agg(t, v) css,
       counter_series_agg(t, v, 'reset', NULL, '15 minutes', '2 minutes') css_snap,
       series_agg(t, v) ss
FROM (VALUES ('2026-10-15 07:20:28'::timestamptz, 2102.0::float8), ('2026-10-15 12:00:44', 2110.5), ('2026-10-15 23:59:00', 2134.006)) x(t, v);
SELECT 'T-E01 counter_state text' AS id, cs::text FROM e1;
SELECT 'T-E01 explain(counter_state)' AS id, explain(cs) FROM e1;
SELECT 'T-E01 counter checks' AS id,
  (explain(cs)->>'first_ts')::timestamptz = first_time(cs) AS first_ok, (explain(cs)->>'last_ts')::timestamptz = last_time(cs) AS last_ok,
  (explain(cs)->>'delta')::float8 = delta(cs) AS delta_ok, (explain(cs)->>'n')::bigint = num_points(cs) AS n_ok,
  (explain(cs)->>'first_val')::float8 = first_val(cs) AND (explain(cs)->>'last_val')::float8 = last_val(cs) AS vals_ok,
  (explain(cs)->>'bucket_start')::timestamptz = lower(bucket_range(cs)) AND (explain(cs)->>'bucket_end')::timestamptz = upper(bucket_range(cs)) AS bucket_ok,
  (explain(cs)->>'span_seconds')::float8 = extract(epoch FROM last_time(cs) - first_time(cs))::float8 AS span_ok,
  explain(cs)->>'v' AS v, explain(cs)->>'first_ts' AS first_ts_text
FROM e1;
-- v1 text (shape of the 06:55 meter example, v0.2 format) is still readable
SELECT 'T-E01 explain(v1 counter_state)' AS id, explain(s) j, first_time(s) ft, bucket_range(s) br
FROM (SELECT '{"v":1,"policy":"reset","n":97,"first_ts":845395228000000,"first_val":2102.0,"first_epoch":null,"last_ts":845481610000000,"last_val":2134.006,"last_epoch":null,"delta":32.006,"drops":0,"epoch_changes":0}'::counter_state s) z;
SELECT 'T-E01 explain(counter_series_state)' AS id, explain(css) - 'points' AS summary, explain(css)->'points' AS points FROM e1;
SELECT 'T-E01 explain(snapped)' AS id, explain(css_snap)->'snap' AS snap, explain(css_snap)->'points' AS points, snap_outliers(css_snap) AS outliers FROM e1;
SELECT 'T-E01 explain(series_state)' AS id, explain(ss) FROM e1;
SELECT 'T-E01 session TimeZone UTC renders UTC' AS id, explain(cs)->>'first_ts' AS first_ts_text_utc FROM e1, LATERAL (SELECT set_config('TimeZone', 'UTC', true)) s;
COMMIT;
