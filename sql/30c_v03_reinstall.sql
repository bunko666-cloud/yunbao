BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 30c_v03_reinstall.sql : reinstall 0.3.0 after the second fix (localized infinite-origin errors, empty bucket -> NULL, clearer group messages) (pre-release: drop + create; no tables use yunbao types)
SELECT 'tables using yunbao types (must be 0)' AS check_name, count(*) FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
 WHERE a.atttypid::regtype::text LIKE 'yunbao.%' AND c.relkind = 'r' AND a.attnum > 0;
DROP EXTENSION yunbao;
CREATE EXTENSION yunbao VERSION '0.3.0';
SELECT 'objects by kind' AS id, p.prokind, count(*) FROM pg_proc p JOIN pg_depend d ON d.objid = p.oid AND d.classid = 'pg_proc'::regclass
 JOIN pg_extension e ON e.oid = d.refobjid AND e.extname = 'yunbao' WHERE d.deptype = 'e' GROUP BY 2 ORDER BY 2;
SELECT 'bucket_usage family' AS id, p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'yunbao' AND p.proname LIKE 'bucket_usage%' ORDER BY 2;
CREATE TEMP TABLE lit ON COMMIT DROP AS SELECT counter_series_agg(t, v) s FROM (VALUES ('2026-01-01 00:00'::timestamptz, 0::float8), ('2026-01-01 01:00', 4)) z(t, v);
SELECT 'v0.2 literal call shapes' AS id, x.shape, t.err(x.q) err FROM (VALUES
 ('grid 4 untyped literals', $q$SELECT * FROM yunbao.bucket_usage((SELECT s FROM lit), '2026-01-01 00:00', '2026-01-01 01:00', '15 minutes')$q$),
 ('ranges 2 args literal', $q$SELECT * FROM yunbao.bucket_usage((SELECT s FROM lit), '{"[2026-01-01 00:00,2026-01-01 00:30)"}')$q$),
 ('ranges 3 args literal', $q$SELECT * FROM yunbao.bucket_usage((SELECT s FROM lit), '{"[2026-01-01 00:00,2026-01-01 00:30)"}', '2 hours')$q$),
 ('bucket_usage_ranges 4 literals', $q$SELECT * FROM yunbao.bucket_usage_ranges((SELECT s FROM lit), '{"[2026-01-01 00:00,2026-01-01 00:30)"}', '10 minutes', 'null')$q$),
 ('bucket_demand 4 literals', $q$SELECT * FROM yunbao.bucket_demand((SELECT s FROM lit), '2026-01-01 00:00', '2026-01-01 01:00', '15 minutes')$q$)) x(shape, q);
SELECT 'clearer messages' AS id, x.k, t.err(x.q) FROM (VALUES
 ('snap: same value, different epoch', $q$SELECT yunbao.counter_series_agg(t, v, 'reset', e, '15 minutes', '2 minutes') FROM (VALUES ('2026-01-01 10:59:59'::timestamptz, 8::float8, 1::bigint), ('2026-01-01 11:00:01', 8, 2)) z(t, v, e)$q$),
 ('snap differs within a group', $q$SELECT yunbao.counter_series_agg(t, 1, 'reset', NULL, s, '1 minute') FROM (VALUES ('2026-01-01 10:00'::timestamptz, '15 minutes'::interval), ('2026-01-01 11:00', '5 minutes')) z(t, s)$q$),
 ('spike_mode differs within a group', $q$SELECT yunbao.quality_agg(t, 1, '1 hour', 5, m) FROM (VALUES ('2026-01-01 10:00'::timestamptz, 'delta'), ('2026-01-01 11:00', 'rate')) z(t, m)$q$),
 ('bucket differs within a group', $q$SELECT yunbao.counter_agg(t, 1, 'reset', NULL, b) FROM (VALUES ('2026-01-01 00:10'::timestamptz, '[2026-01-01 00:00,2026-01-01 01:00)'::tstzrange), ('2026-01-01 00:20', '[2026-01-01 00:00,2026-01-01 02:00)')) x(t, b)$q$),
 ('snap: different values (unchanged)', $q$SELECT yunbao.counter_series_agg(t, v, 'reset', NULL, '15 minutes', '2 minutes') FROM (VALUES ('2026-01-01 10:59:59'::timestamptz, 8::float8), ('2026-01-01 11:00:01', 9)) z(t, v)$q$)) x(k, q);
SELECT 'yunbao_version()' AS id, yunbao_version();
COMMIT;
