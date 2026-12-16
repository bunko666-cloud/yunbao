\set VERBOSITY verbose
\pset null '[NULL]'

\echo === rollover hand case ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL TimeZone = 'UTC';
WITH s AS (
  SELECT yunbao.counter_agg(ts, v, 'reset', NULL, NULL, 99999, 1, 100, 100) AS cs
  FROM (VALUES
    ('2026-01-01 00:00+00'::timestamptz, 99990.0),
    ('2026-01-01 01:00+00'::timestamptz, 99995.0),
    ('2026-01-01 02:00+00'::timestamptz, 3.0),
    ('2026-01-01 03:00+00'::timestamptz, 10.0)
  ) x(ts, v)
)
SELECT yunbao.delta(cs) AS delta, yunbao.rollover_count(cs) AS rollover_count, yunbao.drops(cs) AS drops,
       yunbao.explain(cs)->>'v' AS v
FROM s;
COMMIT;

\echo === same data rollover off ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
WITH s AS (
  SELECT yunbao.counter_agg(ts, v) AS cs
  FROM (VALUES
    ('2026-01-01 00:00+00'::timestamptz, 99990.0),
    ('2026-01-01 01:00+00'::timestamptz, 99995.0),
    ('2026-01-01 02:00+00'::timestamptz, 3.0),
    ('2026-01-01 03:00+00'::timestamptz, 10.0)
  ) x(ts, v)
)
SELECT yunbao.delta(cs) AS delta, yunbao.rollover_count(cs) AS rollover_count, yunbao.drops(cs) AS drops,
       yunbao.explain(cs)->>'v' AS v
FROM s;
COMMIT;

\echo === decrease far from max is not rollover ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT yunbao.delta(cs) AS delta, yunbao.rollover_count(cs) AS rollover_count, yunbao.drops(cs) AS drops
FROM (
  SELECT yunbao.counter_agg(ts, v, 'reset', NULL, NULL, 99999, 1, 100, 100) AS cs
  FROM (VALUES
    ('2026-01-01 00:00+00'::timestamptz, 50000.0),
    ('2026-01-01 01:00+00'::timestamptz, 10.0)
  ) x(ts, v)
) s;
COMMIT;

\echo === decrease near max but not near zero is not rollover ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT yunbao.delta(cs) AS delta, yunbao.rollover_count(cs) AS rollover_count, yunbao.drops(cs) AS drops
FROM (
  SELECT yunbao.counter_agg(ts, v, 'reset', NULL, NULL, 99999, 1, 100, 100) AS cs
  FROM (VALUES
    ('2026-01-01 00:00+00'::timestamptz, 99990.0),
    ('2026-01-01 01:00+00'::timestamptz, 80000.0)
  ) x(ts, v)
) s;
COMMIT;

\echo === epoch change wins over rollover ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT yunbao.delta(cs) AS delta, yunbao.rollover_count(cs) AS rollover_count, yunbao.epoch_changes(cs) AS epoch_changes, yunbao.drops(cs) AS drops
FROM (
  SELECT yunbao.counter_agg(ts, v, 'reset', e, NULL, 99999, 1, 100, 100) AS cs
  FROM (VALUES
    ('2026-01-01 00:00+00'::timestamptz, 99990.0, 1::bigint),
    ('2026-01-01 01:00+00'::timestamptz, 3.0, 2::bigint)
  ) x(ts, v, e)
) s;
COMMIT;

\echo === series bucket_usage rollover_count ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL TimeZone = 'UTC';
SELECT bucket_start, bucket_end, usage, rollover_count, status
FROM yunbao.bucket_usage(
  (SELECT yunbao.counter_series_agg(ts, v, 'reset', NULL, NULL, NULL, 99999, 1, 100, 100)
   FROM (VALUES
     ('2026-01-01 00:00+00'::timestamptz, 99990.0),
     ('2026-01-01 01:00+00'::timestamptz, 99995.0),
     ('2026-01-01 02:00+00'::timestamptz, 3.0),
     ('2026-01-01 03:00+00'::timestamptz, 10.0)
   ) x(ts, v)),
  '2026-01-01 00:00+00', '2026-01-01 03:00+00', '1 hour');
COMMIT;

\echo === rollup across rollover boundary ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT yunbao.delta(yunbao.rollup(cs)) AS delta, yunbao.rollover_count(yunbao.rollup(cs)) AS rollover_count
FROM (
  SELECT yunbao.counter_agg(ts, v, 'reset', NULL, tstzrange('2026-01-01 00:00+00','2026-01-01 02:00+00','[)'), 99999, 1, 100, 100) AS cs
  FROM (VALUES
    ('2026-01-01 00:10+00'::timestamptz, 99990.0),
    ('2026-01-01 01:50+00'::timestamptz, 99995.0)
  ) a(ts, v)
  UNION ALL
  SELECT yunbao.counter_agg(ts, v, 'reset', NULL, tstzrange('2026-01-01 02:00+00','2026-01-01 04:00+00','[)'), 99999, 1, 100, 100)
  FROM (VALUES
    ('2026-01-01 02:10+00'::timestamptz, 3.0),
    ('2026-01-01 03:50+00'::timestamptz, 10.0)
  ) b(ts, v)
) q;
COMMIT;

\echo === missing near distances ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT yunbao.counter_agg(ts, v, 'reset', NULL, NULL, 99999, 1, NULL, NULL)
FROM (VALUES ('2026-01-01 00:00+00'::timestamptz, 1.0)) x(ts, v);
ROLLBACK;

\echo === invalid rollover_max ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT yunbao.counter_agg(ts, v, 'reset', NULL, NULL, -1, 1, 100, 100)
FROM (VALUES ('2026-01-01 00:00+00'::timestamptz, 1.0)) x(ts, v);
ROLLBACK;

\echo === reading above rollover_max ===
BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SELECT yunbao.counter_agg(ts, v, 'reset', NULL, NULL, 99999, 1, 100, 100)
FROM (VALUES ('2026-01-01 00:00+00'::timestamptz, 100000.0)) x(ts, v);
ROLLBACK;
