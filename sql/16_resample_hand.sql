BEGIN;
SET LOCAL statement_timeout = '120s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 16_resample_hand.sql : T-R01, T-R03
CREATE TEMP TABLE hp(t timestamptz, v float8) ON COMMIT DROP;
INSERT INTO hp VALUES ('2026-01-01 00:00',0),('2026-01-01 00:10',10),('2026-01-01 00:40',40);
CREATE TEMP TABLE ex(method text, stale interval, t timestamptz, expected float8) ON COMMIT DROP;
INSERT INTO ex VALUES
 ('locf','20 min','2026-01-01 00:00',0),('locf','20 min','2026-01-01 00:15',10),('locf','20 min','2026-01-01 00:30',10),('locf','20 min','2026-01-01 00:45',40),
 ('locf','15 min','2026-01-01 00:00',0),('locf','15 min','2026-01-01 00:15',10),('locf','15 min','2026-01-01 00:30',NULL),('locf','15 min','2026-01-01 00:45',40),
 ('linear','30 min','2026-01-01 00:00',0),('linear','30 min','2026-01-01 00:15',15),('linear','30 min','2026-01-01 00:30',30),('linear','30 min','2026-01-01 00:45',NULL),
 ('linear','20 min','2026-01-01 00:00',0),('linear','20 min','2026-01-01 00:15',NULL),('linear','20 min','2026-01-01 00:30',NULL),('linear','20 min','2026-01-01 00:45',NULL),
 ('linear',NULL,'2026-01-01 00:00',0),('linear',NULL,'2026-01-01 00:15',15),('linear',NULL,'2026-01-01 00:30',30),('linear',NULL,'2026-01-01 00:45',NULL);
SELECT 'T-R01' id, e.method, e.stale, e.t, e.expected, r.value got, (e.expected IS NOT DISTINCT FROM r.value) ok
FROM ex e JOIN LATERAL (SELECT * FROM resample((SELECT series_agg(t, v) FROM hp), '2026-01-01 00:00', '2026-01-01 01:00', '15 min', e.method, e.stale)) r ON r.ts = e.t
ORDER BY e.method, e.stale NULLS LAST, e.t;
SELECT 'T-R01 grid count / half-open' id, count(*) n, max(ts) last_grid FROM resample((SELECT series_agg(t, v) FROM hp), '2026-01-01 00:00', '2026-01-01 01:00', '15 min', 'locf', NULL);
SELECT 'T-R01 before first point' id, value FROM resample((SELECT series_agg(t, v) FROM hp), '2025-12-31 23:45', '2026-01-01 00:00', '15 min', 'locf', NULL);
SELECT 'T-R01 NULL series -> empty' id, count(*) FROM resample(NULL, '2026-01-01', '2026-01-02', '1 hour', 'locf', NULL);
SELECT 'T-R03 month step' id, t.err($q$SELECT * FROM yunbao.resample((SELECT yunbao.series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) s(t,v)), '2026-01-01', '2026-03-01', '1 month', 'locf', NULL)$q$) result
UNION ALL SELECT 'T-R03 zero step', t.err($q$SELECT * FROM yunbao.resample((SELECT yunbao.series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) s(t,v)), '2026-01-01', '2026-01-02', '0', 'locf', NULL)$q$)
UNION ALL SELECT 'T-R03 unknown method', t.err($q$SELECT * FROM yunbao.resample((SELECT yunbao.series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) s(t,v)), '2026-01-01', '2026-01-02', '1 hour', 'cubic', NULL)$q$)
UNION ALL SELECT 'T-R03 negative max_stale', t.err($q$SELECT * FROM yunbao.resample((SELECT yunbao.series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) s(t,v)), '2026-01-01', '2026-01-02', '1 hour', 'locf', '-1 min')$q$)
UNION ALL SELECT 'T-R03 too many grid points', t.err($q$SELECT count(*) FROM yunbao.resample((SELECT yunbao.series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8)) s(t,v)), '2000-01-01', '2026-01-02', '1 second', 'locf', NULL)$q$)
UNION ALL SELECT 'series_agg conflict', t.err($q$SELECT yunbao.series_agg(t, v) FROM (VALUES ('2026-01-01'::timestamptz, 1::float8),('2026-01-01', 2)) s(t,v)$q$);
COMMIT;
