BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL TimeZone = 'Asia/Taipei';

-- 1. Out-of-order smart lighting power readings (W) with 2h power outage (01:00..03:00)
CREATE TEMP TABLE lamp_power (ts timestamptz, watts float8);
INSERT INTO lamp_power VALUES
  ('2026-12-17 03:00+08', 50),
  ('2026-12-17 00:30+08', 200),
  ('2026-12-17 04:00+08', 50),
  ('2026-12-17 00:00+08', 100),
  ('2026-12-17 01:00+08', 200);

SELECT 'lamp_summary' AS case_name,
       yunbao.integral(s, 'linear', '45 minutes', '1 hour') AS lin_wh_gap,
       yunbao.time_weighted_avg(s, 'linear', '45 minutes') AS lin_twa_w,
       yunbao.integral(s, 'locf', '45 minutes', '1 hour') AS locf_wh_gap,
       yunbao.time_weighted_avg(s, 'locf', '45 minutes') AS locf_twa_w,
       yunbao.integral(s, 'linear', NULL, '1 hour') AS lin_wh_nogap
FROM (SELECT yunbao.series_agg(ts, watts) AS s FROM lamp_power) q;

-- Cross-check against pure SQL
WITH ord AS (
  SELECT ts, watts,
         lead(ts) OVER (ORDER BY ts) AS next_ts,
         lead(watts) OVER (ORDER BY ts) AS next_w
  FROM lamp_power
)
SELECT 'pure_sql_check' AS case_name,
       sum(CASE WHEN next_ts - ts <= interval '45 minutes'
                THEN 0.5 * (watts + next_w) * extract(epoch FROM next_ts - ts) / 3600.0 END) AS sql_lin_wh,
       sum(CASE WHEN next_ts - ts <= interval '45 minutes'
                THEN watts * extract(epoch FROM next_ts - ts) / 3600.0 END) AS sql_locf_wh
FROM ord WHERE next_ts IS NOT NULL;

-- 2. Bucket integral on lamp_power (hourly 00:00..05:00)
SELECT to_char(b.bucket_start AT TIME ZONE 'Asia/Taipei', 'HH24:MI') AS b_start,
       to_char(b.bucket_end   AT TIME ZONE 'Asia/Taipei', 'HH24:MI') AS b_end,
       b.integral, b.covered_seconds, b.gap_seconds, b.readings, b.status
FROM (SELECT yunbao.series_agg(ts, watts) AS s FROM lamp_power) q,
     LATERAL yunbao.bucket_integral(q.s, '2026-12-17 00:00+08', '2026-12-17 05:00+08',
                                    '1 hour', 'linear', '45 minutes', '1 hour') b;

-- 3. Cross-bucket linear split + partial + gap in same bucket
CREATE TEMP TABLE ramp_power (ts timestamptz, watts float8);
INSERT INTO ramp_power VALUES
  ('2026-12-17 00:15+08', 0),
  ('2026-12-17 01:45+08', 90),
  ('2026-12-17 02:30+08', 90),
  ('2026-12-17 03:00+08', 90);

SELECT to_char(b.bucket_start AT TIME ZONE 'Asia/Taipei', 'HH24:MI') AS b_start,
       to_char(b.bucket_end   AT TIME ZONE 'Asia/Taipei', 'HH24:MI') AS b_end,
       b.integral, b.covered_seconds, b.gap_seconds, b.readings, b.status
FROM (SELECT yunbao.series_agg(ts, watts) AS s FROM ramp_power) q,
     LATERAL yunbao.bucket_integral(q.s, '2026-12-17 00:00+08', '2026-12-17 03:00+08',
                                    '1 hour', 'linear', '2 hours', '1 hour') b;

-- Same ramp_power with max_gap = 40 minutes: 01:45..02:30 (45m) is a gap!
SELECT 'ramp_with_gap' AS case_name,
       to_char(b.bucket_start AT TIME ZONE 'Asia/Taipei', 'HH24:MI') AS b_start,
       b.integral, b.covered_seconds, b.gap_seconds, b.status
FROM (SELECT yunbao.series_agg(ts, watts) AS s FROM ramp_power) q,
     LATERAL yunbao.bucket_integral(q.s, '2026-12-17 01:00+08', '2026-12-17 03:00+08',
                                    '1 hour', 'linear', '40 minutes', '1 hour') b;

-- 4. Single point -> NULL
SELECT 'single_point' AS case_name,
       yunbao.integral(s) AS i,
       yunbao.time_weighted_avg(s) AS twa
FROM (SELECT yunbao.series_agg('2026-12-17 00:00+08'::timestamptz, 100::float8) AS s) q;

-- 5. Error & English HINT checks
DO $$
DECLARE
  st yunbao.series_state;
  msg text;
  hnt text;
BEGIN
  SELECT yunbao.series_agg(ts, watts) INTO st FROM lamp_power;

  BEGIN
    PERFORM yunbao.integral(st, 'cubic');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT, hnt = PG_EXCEPTION_HINT;
    RAISE NOTICE 'err_method: % | HINT: %', msg, hnt;
  END;

  BEGIN
    PERFORM yunbao.integral(st, 'linear', NULL, '0 seconds');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT, hnt = PG_EXCEPTION_HINT;
    RAISE NOTICE 'err_unit: % | HINT: %', msg, hnt;
  END;

  BEGIN
    PERFORM yunbao.integral(st, 'linear', '-5 minutes', '1 hour');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT, hnt = PG_EXCEPTION_HINT;
    RAISE NOTICE 'err_max_gap: % | HINT: %', msg, hnt;
  END;

  BEGIN
    PERFORM * FROM yunbao.bucket_integral(st, '2026-12-17 00:00+08', '2026-12-17 01:00+08', '0 minutes');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS msg = MESSAGE_TEXT, hnt = PG_EXCEPTION_HINT;
    RAISE NOTICE 'err_width: % | HINT: %', msg, hnt;
  END;
END $$;

COMMIT;
