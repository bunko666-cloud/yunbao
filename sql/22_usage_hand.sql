BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '2GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 22_usage_hand.sql : T-B01..T-B03 hand cases for counter_series_agg / bucket_usage / bucket_demand
CREATE TEMP TABLE c1(t timestamptz, v float8) ON COMMIT DROP;
INSERT INTO c1 VALUES ('2026-01-01 00:00',0),('2026-01-01 00:10',10),('2026-01-01 00:40',40);
SELECT 'T-B01 grid' AS id, b.*, e.exp_usage, e.exp_status, (b.usage IS NOT DISTINCT FROM e.exp_usage AND b.status = e.exp_status AND b.readings = e.exp_n) AS ok
FROM bucket_usage((SELECT counter_series_agg(t, v) FROM c1), '2026-01-01 00:00', '2026-01-01 01:00', '15 minutes') b
JOIN (VALUES ('2026-01-01 00:00'::timestamptz, 15::float8, 'ok', 2), ('2026-01-01 00:15', 15, 'ok', 0), ('2026-01-01 00:30', 10, 'partial', 1), ('2026-01-01 00:45', NULL, 'no_data', 0)) e(bs, exp_usage, exp_status, exp_n) ON e.bs = b.bucket_start;
SELECT 'T-B01 sum = delta' AS id, sum(usage) AS sum_usage, (SELECT delta(counter_agg(t, v)) FROM c1) AS delta FROM bucket_usage((SELECT counter_series_agg(t, v) FROM c1), '2026-01-01 00:00', '2026-01-01 01:00', '15 minutes');
SELECT 'T-B01 empty buckets kept (max_gap 20 min)' AS id, b.* FROM bucket_usage((SELECT counter_series_agg(t, v) FROM (VALUES ('2026-01-01 00:00'::timestamptz, 0::float8), ('2026-01-01 01:00', 60)) x(t, v)), '2026-01-01 00:00', '2026-01-01 01:00', '15 minutes', '20 minutes') b;
SELECT 'T-B01 demand' AS id, d.* FROM bucket_demand((SELECT counter_series_agg(t, v) FROM c1), '2026-01-01 00:00', '2026-01-01 01:00') d;
-- T-B02 policy and epoch
CREATE TEMP TABLE c2(t timestamptz, v float8, e bigint) ON COMMIT DROP;
INSERT INTO c2 VALUES ('2026-01-01 00:00',10,1),('2026-01-01 00:15',12,1),('2026-01-01 00:30',1,1),('2026-01-01 00:45',3,1);
SELECT 'T-B02 reset' AS id, array_agg(usage ORDER BY bucket_start) usages, sum(usage) s, (SELECT delta(counter_agg(t, v)) FROM c2) delta
FROM bucket_usage((SELECT counter_series_agg(t, v) FROM c2), '2026-01-01 00:00', '2026-01-01 00:45', '15 minutes')
UNION ALL SELECT 'T-B02 ignore', array_agg(usage ORDER BY bucket_start), sum(usage), (SELECT delta(counter_agg(t, v, 'ignore')) FROM c2)
FROM bucket_usage((SELECT counter_series_agg(t, v, 'ignore') FROM c2), '2026-01-01 00:00', '2026-01-01 00:45', '15 minutes')
UNION ALL SELECT 'T-B02 epoch', array_agg(usage ORDER BY bucket_start), sum(usage), (SELECT delta(counter_agg(t, v, 'reset', e)) FROM (VALUES ('2026-01-01 00:00'::timestamptz,100::float8,1::bigint),('2026-01-01 00:15',105,1),('2026-01-01 02:00',0,2),('2026-01-01 02:15',4,2)) x(t,v,e))
FROM bucket_usage((SELECT counter_series_agg(t, v, 'reset', e) FROM (VALUES ('2026-01-01 00:00'::timestamptz,100::float8,1::bigint),('2026-01-01 00:15',105,1),('2026-01-01 02:00',0,2),('2026-01-01 02:15',4,2)) x(t,v,e)), '2026-01-01 00:00', '2026-01-01 02:15', '15 minutes');
-- T-B03 arbitrary ranges (unordered, overlapping), errors, format
SELECT 'T-B03 ranges' AS id, b.* FROM bucket_usage((SELECT counter_series_agg(t, v) FROM c1),
  ARRAY[tstzrange('2026-01-01 00:05','2026-01-01 00:25'), tstzrange('2025-12-31 23:00','2026-01-01 00:00'), tstzrange('2026-01-01 00:00','2026-01-01 02:00'), tstzrange('2026-01-01 00:20','2026-01-01 00:35','[]')]) b;
SELECT 'T-B03 errors' AS id, v.id2, t.err(v.q) result FROM (VALUES
 ('empty range', $q$SELECT * FROM yunbao.bucket_usage((SELECT yunbao.counter_series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) x(t,v)), ARRAY['empty'::tstzrange])$q$),
 ('infinite range', $q$SELECT * FROM yunbao.bucket_usage((SELECT yunbao.counter_series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) x(t,v)), ARRAY[tstzrange('2026-01-01', NULL)])$q$),
 ('month width', $q$SELECT * FROM yunbao.bucket_usage((SELECT yunbao.counter_series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) x(t,v)), '2026-01-01', '2026-03-01', '1 month')$q$),
 ('zero width', $q$SELECT * FROM yunbao.bucket_usage((SELECT yunbao.counter_series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) x(t,v)), '2026-01-01', '2026-03-01', '0')$q$),
 ('max_gap 0', $q$SELECT * FROM yunbao.bucket_usage((SELECT yunbao.counter_series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) x(t,v)), '2026-01-01', '2026-01-02', '1 hour', '0')$q$),
 ('duplicate ts conflict', $q$SELECT yunbao.counter_series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8), ('2026-01-01', 2)) x(t,v)$q$),
 ('negative under reset', $q$SELECT yunbao.counter_series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, -1::float8)) x(t,v)$q$)) v(id2, q);
SELECT 'T-B03 format' AS id, s::text AS json_text, (s::text)::counter_series_state::text = s::text AS roundtrip FROM (SELECT counter_series_agg(t, v) s FROM c1) x;
COMMIT;
