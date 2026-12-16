BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
\set VERBOSITY verbose
\pset null '[NULL]'

\echo === explain counter_state under Asia/Taipei ===
SET LOCAL TimeZone = 'Asia/Taipei';
SELECT yunbao.explain(yunbao.counter_agg(ts, v)) AS explained
FROM (VALUES
  ('2026-01-01 00:00:00+00'::timestamptz, 10.0),
  ('2026-01-01 01:00:00.123456+00'::timestamptz, 12.5)
) s(ts, v);

\echo === explain counter_state under UTC ===
SET LOCAL TimeZone = 'UTC';
SELECT yunbao.explain(yunbao.counter_agg(ts, v)) AS explained
FROM (VALUES
  ('2026-01-01 00:00:00+00'::timestamptz, 10.0),
  ('2026-01-01 01:00:00.123456+00'::timestamptz, 12.5)
) s(ts, v);

\echo === explain series_state under Asia/Kolkata ===
SET LOCAL TimeZone = 'Asia/Kolkata';
SELECT yunbao.explain(yunbao.series_agg(ts, v)) AS explained
FROM (VALUES
  ('2026-01-01 00:00:00+00'::timestamptz, 1.0),
  ('2026-01-01 00:30:00+00'::timestamptz, 2.0)
) s(ts, v);

\echo === explain counter_series_state under Asia/Taipei ===
SET LOCAL TimeZone = 'Asia/Taipei';
SELECT yunbao.explain(yunbao.counter_series_agg(ts, v)) AS explained
FROM (VALUES
  ('2026-01-01 00:00:00+00'::timestamptz, 10.0),
  ('2026-01-01 01:00:00+00'::timestamptz, 12.0)
) s(ts, v);

COMMIT;

\echo === invalid policy ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT yunbao.counter_agg(ts, v, 'bogus') FROM (VALUES ('2026-01-01 00:00+00'::timestamptz, 1.0)) s(ts, v);
ROLLBACK;

\echo === invalid gap ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT yunbao.rollup(s, NULL, 'bogus') FROM (
  SELECT yunbao.counter_agg(ts, v, 'reset', NULL, tstzrange('2026-01-01 00:00+00','2026-01-01 01:00+00','[)')) AS s
  FROM (VALUES ('2026-01-01 00:10+00'::timestamptz, 1.0)) x(ts, v)
) q;
ROLLBACK;

\echo === invalid on_overlap ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT yunbao.rollup(s, 'bogus', NULL) FROM (
  SELECT yunbao.counter_agg(ts, v) AS s
  FROM (VALUES ('2026-01-01 00:10+00'::timestamptz, 1.0)) x(ts, v)
) q;
ROLLBACK;

\echo === invalid on_gap ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT * FROM yunbao.bucket_usage(
  yunbao.counter_series_agg(ts, v),
  '2026-01-01 00:00+00'::timestamptz,
  '2026-01-01 02:00+00'::timestamptz,
  '1 hour'::interval,
  NULL,
  'bogus')
FROM (VALUES ('2026-01-01 00:10+00'::timestamptz, 1.0), ('2026-01-01 01:10+00'::timestamptz, 2.0)) s(ts, v);
ROLLBACK;

\echo === invalid spike_mode ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT yunbao.quality_agg(ts, v, '1 hour'::interval, 1.0, 'bogus')
FROM (VALUES ('2026-01-01 00:10+00'::timestamptz, 1.0)) s(ts, v);
ROLLBACK;

\echo === invalid resample ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT * FROM yunbao.resample(yunbao.series_agg(ts, v), '2026-01-01 00:00+00'::timestamptz, '2026-01-01 01:00+00'::timestamptz, '15 minutes'::interval, 'bogus')
FROM (VALUES ('2026-01-01 00:10+00'::timestamptz, 1.0)) s(ts, v);
ROLLBACK;
