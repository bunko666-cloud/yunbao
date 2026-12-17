BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL TIME ZONE 'Asia/Taipei';

-- 1. Linear crossing symmetry, single-sided & double-sided bounds, gap skip
-- Timeline (minutes from 00:00):
--   00:00 -> 6°C
--   00:20 -> 10°C  (linear: crosses 8°C at 00:10 => >=8 for 10 min; [2,8] for 10 min)
--   00:40 -> 6°C   (linear: crosses 8°C at 00:30 => >=8 for 10 min; [2,8] for 10 min)
--   00:50 -> 0°C   (linear: crosses 2°C at 00:46:40 => <=2 for 3.3333... min; [2,8] for 6.6666... min)
--   02:50 -> 12°C  (2h gap > max_gap 30m => skipped!)
--   03:00 -> 12°C  (10 min flat at 12°C => >=8 for 10 min; [2,8] for 0 min)
-- Total linear (minutes):
--   >= 8°C : 10 + 10 + 0 + 10 = 30 min
--   <= 2°C : 0 + 0 + 10/3 + 0 = 3.333333... min (200 sec)
--   [2, 8] : 10 + 10 + 20/3 + 0 = 26.666666... min (1600 sec)
--   covered: 20 + 20 + 10 + 10 = 60 min (3600 sec)
--   check sum: 30 + 10/3 + 80/3 = 60 min!
-- Total locf (minutes):
--   [00:00..00:20) v=6  => [2,8]: 20m
--   [00:20..00:40) v=10 => >=8:   20m
--   [00:40..00:50) v=6  => [2,8]: 10m
--   [02:50..03:00) v=12 => >=8:   10m
--   locf >=8: 30m, <=2: 0m, [2,8]: 30m

DO $$
DECLARE
  s yunbao.series_state;
  hi_lin float8;
  lo_lin float8;
  ok_lin float8;
  hi_locf float8;
  ok_locf float8;
  b_sum float8;
  b_gap float8;
  err_hint text;
BEGIN
  SELECT yunbao.series_agg(ts, temp) INTO s
  FROM (VALUES
    ('2026-12-17 00:00+08'::timestamptz,  6.0::float8),
    ('2026-12-17 00:20+08',              10.0),
    ('2026-12-17 00:40+08',               6.0),
    ('2026-12-17 00:50+08',               0.0),
    ('2026-12-17 02:50+08',              12.0),
    ('2026-12-17 03:00+08',              12.0)
  ) v(ts, temp);

  hi_lin := yunbao.time_in_range(s, 8.0, NULL, 'linear', '30 minutes', '1 minute');
  lo_lin := yunbao.time_in_range(s, NULL, 2.0, 'linear', '30 minutes', '1 second');
  ok_lin := yunbao.time_in_range(s, 2.0, 8.0,  'linear', '30 minutes', '1 second');

  IF abs(hi_lin - 30.0) > 1e-9 THEN
    RAISE EXCEPTION 'hi_lin expected 30.0 min, got %', hi_lin;
  END IF;
  IF abs(lo_lin - 200.0) > 1e-6 THEN
    RAISE EXCEPTION 'lo_lin expected 200.0 sec, got %', lo_lin;
  END IF;
  IF abs(ok_lin - 1600.0) > 1e-6 THEN
    RAISE EXCEPTION 'ok_lin expected 1600.0 sec, got %', ok_lin;
  END IF;

  hi_locf := yunbao.time_in_range(s, 8.0, NULL, 'locf', '30 minutes', '1 minute');
  ok_locf := yunbao.time_in_range(s, 2.0, 8.0,  'locf', '30 minutes', '1 minute');
  IF abs(hi_locf - 30.0) > 1e-9 OR abs(ok_locf - 30.0) > 1e-9 THEN
    RAISE EXCEPTION 'locf mismatch: hi=% ok=%', hi_locf, ok_locf;
  END IF;

  -- Additivity across 15-minute buckets
  SELECT sum(duration), sum(gap_seconds) INTO b_sum, b_gap
  FROM yunbao.bucket_time_in_range(
    s,
    '2026-12-17 00:00+08', '2026-12-17 03:00+08', '15 minutes',
    8.0, NULL, 'linear', '30 minutes', '1 minute'
  );
  IF abs(b_sum - hi_lin) > 1e-9 THEN
    RAISE EXCEPTION 'bucket sum (%) != whole range (%)', b_sum, hi_lin;
  END IF;
  IF abs(b_gap - 7200.0) > 1e-6 THEN
    RAISE EXCEPTION 'bucket gap expected 7200s, got %', b_gap;
  END IF;

  -- Error HINT checks
  BEGIN
    PERFORM yunbao.time_in_range(s, NULL, NULL);
    RAISE EXCEPTION 'expected error on NULL/NULL bounds';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS err_hint = PG_EXCEPTION_HINT;
    IF err_hint IS NULL OR err_hint = '' THEN
      RAISE EXCEPTION 'missing HINT on NULL/NULL bounds';
    END IF;
  END;

  BEGIN
    PERFORM yunbao.time_in_range(s, 10.0, 5.0);
    RAISE EXCEPTION 'expected error on lower > upper';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS err_hint = PG_EXCEPTION_HINT;
    IF err_hint IS NULL OR err_hint = '' THEN
      RAISE EXCEPTION 'missing HINT on lower > upper';
    END IF;
  END;

  RAISE NOTICE 'ALL_44_TIME_IN_RANGE_PASSED';
END $$;
COMMIT;
