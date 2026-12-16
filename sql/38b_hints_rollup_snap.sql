\set VERBOSITY verbose
\pset null '[NULL]'

\echo === invalid on_gap ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT * FROM yunbao.bucket_usage(
  (SELECT yunbao.counter_series_agg(ts, v) FROM (VALUES
     ('2026-01-01 00:10+00'::timestamptz, 1.0),
     ('2026-01-01 01:10+00'::timestamptz, 2.0)) s(ts, v)),
  '2026-01-01 00:00+00'::timestamptz,
  '2026-01-01 02:00+00'::timestamptz,
  '1 hour'::interval,
  NULL,
  'bogus');
ROLLBACK;

\echo === invalid resample ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT * FROM yunbao.resample(
  (SELECT yunbao.series_agg(ts, v) FROM (VALUES ('2026-01-01 00:10+00'::timestamptz, 1.0)) s(ts, v)),
  '2026-01-01 00:00+00'::timestamptz,
  '2026-01-01 01:00+00'::timestamptz,
  '15 minutes'::interval,
  'bogus');
ROLLBACK;

\echo === rollup not adjacent ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL TimeZone = 'Asia/Taipei';
SELECT yunbao.rollup(cs) FROM (
  SELECT yunbao.counter_agg(ts, v, 'reset', NULL, tstzrange('2026-01-01 01:00','2026-01-01 02:00','[)')) AS cs
  FROM (VALUES ('2026-01-01 01:10'::timestamptz, 10.0), ('2026-01-01 01:50'::timestamptz, 12.0)) a(ts, v)
  UNION ALL
  SELECT yunbao.counter_agg(ts, v, 'reset', NULL, tstzrange('2026-01-01 03:00','2026-01-01 04:00','[)'))
  FROM (VALUES ('2026-01-01 03:10'::timestamptz, 20.0), ('2026-01-01 03:50'::timestamptz, 22.0)) b(ts, v)
) q;
ROLLBACK;

\echo === rollup overlap ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL TimeZone = 'Asia/Taipei';
SELECT yunbao.rollup(cs) FROM (
  SELECT yunbao.counter_agg(ts, v, 'reset', NULL, tstzrange('2026-01-01 00:00','2026-01-01 02:00','[)')) AS cs
  FROM (VALUES ('2026-01-01 00:10'::timestamptz, 10.0), ('2026-01-01 01:50'::timestamptz, 12.0)) a(ts, v)
  UNION ALL
  SELECT yunbao.counter_agg(ts, v, 'reset', NULL, tstzrange('2026-01-01 01:00','2026-01-01 03:00','[)'))
  FROM (VALUES ('2026-01-01 01:10'::timestamptz, 11.0), ('2026-01-01 02:50'::timestamptz, 14.0)) b(ts, v)
) q;
ROLLBACK;

\echo === snap same grid different values ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL TimeZone = 'Asia/Taipei';
SELECT yunbao.counter_series_agg(t, v, 'reset', NULL, '15 minutes', '2 minutes')
FROM (VALUES ('2026-01-01 10:59:59'::timestamptz, 8::float8), ('2026-01-01 11:00:01', 9)) z(t, v);
ROLLBACK;
