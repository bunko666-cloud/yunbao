BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL TIME ZONE 'Asia/Taipei';

DO $$
DECLARE
  s1 yunbao.series_state;
  s2 yunbao.series_state;
  st1 yunbao.state_state;
  st2 yunbao.state_state;
  cf8 yunbao.counter_state;
  ci8 yunbao.icounter_state;
  ci4 yunbao.icounter_state;
  err_hint text;
BEGIN
  -- 1. series_from_arrays (unsorted + NULL pair ignored) matches series_agg
  SELECT yunbao.series_from_arrays(
    ARRAY['2026-12-17 01:00+08'::timestamptz, '2026-12-17 00:00+08', '2026-12-17 00:30+08', '2026-12-17 00:45+08'],
    ARRAY[200.0::float8, 100.0, 200.0, NULL]
  ) INTO s1;
  SELECT yunbao.series_agg(ts, v) INTO s2
  FROM (VALUES
    ('2026-12-17 00:00+08'::timestamptz, 100.0::float8),
    ('2026-12-17 00:30+08',              200.0),
    ('2026-12-17 01:00+08',              200.0)
  ) t(ts, v);
  IF abs(yunbao.integral(s1, 'linear', NULL, '1 hour') - yunbao.integral(s2, 'linear', NULL, '1 hour')) > 1e-12 THEN
    RAISE EXCEPTION 'series_from_arrays integral mismatch';
  END IF;

  -- 2. state_from_arrays matches state_agg
  SELECT yunbao.state_from_arrays(
    ARRAY['2026-12-17 00:30+08'::timestamptz, '2026-12-17 00:00+08', '2026-12-17 01:00+08'],
    ARRAY['DOWN', 'UP', 'UP']
  ) INTO st1;
  SELECT yunbao.state_agg(ts, st) INTO st2
  FROM (VALUES
    ('2026-12-17 00:00+08'::timestamptz, 'UP'),
    ('2026-12-17 00:30+08',              'DOWN'),
    ('2026-12-17 01:00+08',              'UP')
  ) t(ts, st);
  IF (SELECT duration FROM yunbao.state_duration(st1, NULL, '1 minute') WHERE state = 'UP')
     <> (SELECT duration FROM yunbao.state_duration(st2, NULL, '1 minute') WHERE state = 'UP') THEN
    RAISE EXCEPTION 'state_from_arrays mismatch';
  END IF;

  -- 3. counter_from_arrays overloads: float8[], bigint[] (>2^53), int4[]
  cf8 := yunbao.counter_from_arrays(
    ARRAY['2026-12-17 00:00+08'::timestamptz, '2026-12-17 00:10+08'],
    ARRAY[10.5::float8, 15.0::float8]
  );
  ci8 := yunbao.counter_from_arrays(
    ARRAY['2026-12-17 00:01+08'::timestamptz, '2026-12-17 00:00+08'],
    ARRAY[9007199254740995::bigint, 9007199254740992::bigint]
  );
  ci4 := yunbao.counter_from_arrays(
    ARRAY['2026-12-17 00:00+08'::timestamptz, '2026-12-17 00:01+08', '2026-12-17 00:02+08'],
    ARRAY[100::int4, 150::int4, 20::int4],
    'reset'
  );
  IF abs(yunbao.delta(cf8) - 4.5) > 1e-12 OR yunbao.delta(ci8) <> 3 OR yunbao.delta(ci4) <> 70 THEN
    RAISE EXCEPTION 'counter_from_arrays mismatch: f8=% i8=% i4=%',
      yunbao.delta(cf8), yunbao.delta(ci8), yunbao.delta(ci4);
  END IF;

  -- 4. Length mismatch errors with HINT
  BEGIN
    PERFORM yunbao.series_from_arrays(
      ARRAY['2026-12-17 00:00+08'::timestamptz, '2026-12-17 00:01+08'],
      ARRAY[1.0::float8]
    );
    RAISE EXCEPTION 'expected error on array length mismatch';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS err_hint = PG_EXCEPTION_HINT;
    IF err_hint IS NULL OR err_hint = '' THEN
      RAISE EXCEPTION 'missing HINT on array length mismatch';
    END IF;
  END;

  RAISE NOTICE 'ALL_47_FROM_ARRAYS_PASSED';
END $$;
COMMIT;
