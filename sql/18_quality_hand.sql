BEGIN;
SET LOCAL statement_timeout = '120s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 18_quality_hand.sql : T-Q01 (thr 5, max_gap 20 min)
CREATE TEMP TABLE q(t timestamptz, v float8) ON COMMIT DROP;
INSERT INTO q VALUES ('2026-01-01 00:00',10),('2026-01-01 00:15',12),('2026-01-01 00:15',12),('2026-01-01 00:30',13),('2026-01-01 00:30',99),
 ('2026-01-01 00:45',0),('2026-01-01 01:00',14),('2026-01-01 01:15',120),('2026-01-01 01:30',15),('2026-01-01 02:30',16),('2026-01-01 02:45',1),('2026-01-01 03:00',2);
SELECT 'T-Q01' id, j, j @> '{"rows":12,"points":10,"duplicates":1,"conflicts":1,"gaps":1,"max_gap_seconds":3600,"spikes":1,"dips":1,"negative_deltas":3,"negative_deltas_unexplained":1}' AS ok
FROM (SELECT quality_agg(t, v, '20 min', 5) j FROM q) s;
SELECT 'T-Q01 no thresholds' id, j->'gaps' gaps, j->'spikes' spikes, j->'negative_deltas' neg FROM (SELECT quality_agg(t, v, NULL, NULL) j FROM q) s;
SELECT 'T-Q01 max_gap 0' id, t.err($q$SELECT yunbao.quality_agg(t, v, '0', 5) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) s(t,v)$q$) result
UNION ALL SELECT 'T-Q01 thr negative', t.err($q$SELECT yunbao.quality_agg(t, v, '20 min', -1) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) s(t,v)$q$)
UNION ALL SELECT 'T-Q01 thr varies', t.err($q$SELECT yunbao.quality_agg(t, v, '20 min', v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8),('2026-01-02', 2)) s(t,v)$q$);
COMMIT;
