BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL TIME ZONE 'Asia/Taipei';

-- Host / lamp state timeline (out-of-order + exact duplicate):
--   00:00 UP
--   00:20 UP        (20m UP)
--   00:30 DEGRADED  (10m UP -> total 30m UP)
--   00:45 DOWN      (15m DEGRADED)
--   01:00 UP        (15m DOWN)
--   02:30 UP        (90m gap > max_gap 30m => 90m unknown)
--   03:00 OFF       (30m UP -> total 60m UP)
-- Total span = 180m: UP=60m, DEGRADED=15m, DOWN=15m, unknown=90m (pct sum = 1.0)

DO $$
DECLARE
  s yunbao.state_state;
  d_up float8;
  d_deg float8;
  d_down float8;
  d_unk float8;
  pct_sum float8;
  b_up float8;
  b_unk float8;
  ex jsonb;
  err_hint text;
BEGIN
  SELECT yunbao.state_agg(ts, st) INTO s
  FROM (VALUES
    ('2026-12-17 00:45+08'::timestamptz, 'DOWN'),
    ('2026-12-17 00:00+08',              'UP'),
    ('2026-12-17 00:20+08',              'UP'),
    ('2026-12-17 00:20+08',              'UP'),   -- exact duplicate, ignored
    ('2026-12-17 01:00+08',              'UP'),
    ('2026-12-17 00:30+08',              'DEGRADED'),
    ('2026-12-17 02:30+08',              'UP'),
    ('2026-12-17 03:00+08',              'OFF')
  ) v(ts, st);

  SELECT
    max(duration) FILTER (WHERE state = 'UP'),
    max(duration) FILTER (WHERE state = 'DEGRADED'),
    max(duration) FILTER (WHERE state = 'DOWN'),
    max(duration) FILTER (WHERE is_unknown),
    sum(pct)
  INTO d_up, d_deg, d_down, d_unk, pct_sum
  FROM yunbao.state_duration(s, '30 minutes', '1 minute');

  IF abs(d_up - 60.0) > 1e-9 OR abs(d_deg - 15.0) > 1e-9
     OR abs(d_down - 15.0) > 1e-9 OR abs(d_unk - 90.0) > 1e-9 THEN
    RAISE EXCEPTION 'state_duration mismatch: up=% deg=% down=% unk=%', d_up, d_deg, d_down, d_unk;
  END IF;
  IF abs(pct_sum - 1.0) > 1e-9 THEN
    RAISE EXCEPTION 'pct sum expected 1.0, got %', pct_sum;
  END IF;

  -- Bucket additivity on 1-hour buckets [00:00, 03:00)
  SELECT
    sum(duration) FILTER (WHERE state = 'UP'),
    sum(duration) FILTER (WHERE is_unknown)
  INTO b_up, b_unk
  FROM yunbao.bucket_state_duration(
    s, '2026-12-17 00:00+08', '2026-12-17 03:00+08', '1 hour', '30 minutes', '1 minute'
  );
  IF abs(b_up - d_up) > 1e-9 OR abs(b_unk - d_unk) > 1e-9 THEN
    RAISE EXCEPTION 'bucket additivity mismatch: b_up=% b_unk=%', b_up, b_unk;
  END IF;

  -- explain(state_state) fixed UTC
  ex := yunbao.explain(s);
  IF ex->>'type' <> 'state_state' OR ex->>'timezone' <> 'UTC' OR (ex->>'n')::int <> 7 THEN
    RAISE EXCEPTION 'explain(state_state) unexpected: %', ex;
  END IF;

  -- Conflicting state at same timestamp must error with HINT
  BEGIN
    PERFORM yunbao.state_agg(ts, st)
    FROM (VALUES
      ('2026-12-17 00:00+08'::timestamptz, 'UP'),
      ('2026-12-17 00:00+08',              'DOWN')
    ) v(ts, st);
    RAISE EXCEPTION 'expected error on conflicting state at same ts';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS err_hint = PG_EXCEPTION_HINT;
    IF err_hint IS NULL OR err_hint = '' THEN
      RAISE EXCEPTION 'missing HINT on conflicting state';
    END IF;
  END;

  RAISE NOTICE 'ALL_45_STATE_DURATION_PASSED';
END $$;
COMMIT;
