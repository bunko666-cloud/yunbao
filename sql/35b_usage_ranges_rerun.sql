BEGIN;
SET LOCAL statement_timeout = '900s';
SET LOCAL temp_file_limit = '4GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 35b_usage_ranges_rerun.sql : after the fix the range-list on_gap lives in bucket_usage_ranges; rerun the T-B08 range-list cases once. Original: T-B08 hand cases (epoch_change, unknown_seconds, status priority, on_gap), T-B09 100 meters (10 replaced) vs pure SQL, T-B10 on_gap 'null' vs pure SQL
-- ===== T-B08 hand =====
CREATE TEMP TABLE h(t timestamptz, v float8, ep bigint) ON COMMIT DROP;
INSERT INTO h VALUES ('2026-01-01 00:00',100,0),('2026-01-01 00:15',105,0),('2026-01-01 00:30',2,1),('2026-01-01 00:45',4,1),('2026-01-01 02:00',9,1),('2026-01-01 02:15',10,1);
CREATE TEMP TABLE hs ON COMMIT DROP AS SELECT counter_series_agg(t, v, 'reset', ep) s FROM h;
SELECT 'T-B08b priority (bucket_usage_ranges)' AS id, b.idx, b.bucket_start::time || '-' || b.bucket_end::time AS bucket, b.usage, b.unknown_seconds, b.status, n.usage usage_null, x.expect,
  (b.status || ' ' || b.usage::text || ' ' || b.unknown_seconds::text || ' ' || coalesce(n.usage::text, 'NULL')) = x.expect AS ok
FROM hs CROSS JOIN LATERAL bucket_usage_ranges(s, ARRAY['[2026-01-01 00:15,2026-01-01 01:00)', '[2026-01-01 01:30,2026-01-01 02:30)', '[2026-01-01 02:00,2026-01-01 02:30)', '[2025-12-31 23:45,2026-01-01 00:30)']::tstzrange[], '20 minutes') b
JOIN LATERAL bucket_usage_ranges(s, ARRAY['[2026-01-01 00:15,2026-01-01 01:00)', '[2026-01-01 01:30,2026-01-01 02:30)', '[2026-01-01 02:00,2026-01-01 02:30)', '[2025-12-31 23:45,2026-01-01 00:30)']::tstzrange[], '20 minutes', 'null') n ON n.idx = b.idx
JOIN (VALUES (1, 'epoch_change 3 900 NULL'), (2, 'gap 3 0 NULL'), (3, 'partial 1 0 1'), (4, 'epoch_change 5 900 5')) x(idx, expect) ON x.idx = b.idx ORDER BY b.idx;
SELECT 'T-B08b ranges compat and errors' AS id, v.id2, t.err(v.q) result FROM (VALUES
 ('bucket_usage_ranges null without max_gap', $q$SELECT * FROM yunbao.bucket_usage_ranges((SELECT s FROM hs), ARRAY['[2026-01-01 00:00,2026-01-01 01:00)']::tstzrange[], NULL, 'null')$q$),
 ('bucket_usage_ranges unknown on_gap', $q$SELECT * FROM yunbao.bucket_usage_ranges((SELECT s FROM hs), ARRAY['[2026-01-01 00:00,2026-01-01 01:00)']::tstzrange[], '20 minutes', 'zero')$q$),
 ('bucket_usage(tstzrange[]) with 4 args no longer exists', $q$SELECT * FROM yunbao.bucket_usage((SELECT s FROM hs), ARRAY['[2026-01-01 00:00,2026-01-01 01:00)']::tstzrange[], '20 minutes', 'null')$q$)) v(id2, q);
SELECT 'T-B08b bucket_usage(tstzrange[], max_gap) = bucket_usage_ranges(..., interpolate)' AS id, count(*) n,
  count(*) FILTER (WHERE a.usage IS DISTINCT FROM b.usage OR a.status <> b.status OR a.unknown_seconds IS DISTINCT FROM b.unknown_seconds) differ
FROM hs CROSS JOIN LATERAL bucket_usage(s, ARRAY['[2026-01-01 00:15,2026-01-01 01:00)', '[2026-01-01 01:30,2026-01-01 02:30)', '[2026-01-01 02:00,2026-01-01 02:30)', '[2025-12-31 23:45,2026-01-01 00:30)']::tstzrange[], '20 minutes') a
JOIN LATERAL bucket_usage_ranges(s, ARRAY['[2026-01-01 00:15,2026-01-01 01:00)', '[2026-01-01 01:30,2026-01-01 02:30)', '[2026-01-01 02:00,2026-01-01 02:30)', '[2025-12-31 23:45,2026-01-01 00:30)']::tstzrange[], '20 minutes') b ON a.idx = b.idx;
COMMIT;
