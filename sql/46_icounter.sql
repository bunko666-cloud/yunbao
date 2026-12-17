BEGIN;
SET LOCAL statement_timeout = '30s';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL TIME ZONE 'Asia/Taipei';

DO $$
DECLARE
  cs_i8 yunbao.icounter_state;
  cs_i4 yunbao.icounter_state;
  cs_f8 yunbao.counter_state;
  d_i8 numeric;
  d_i4 numeric;
  cs_wrap yunbao.icounter_state;
  cs_rolled yunbao.icounter_state;
  ex jsonb;
BEGIN
  -- 1. > 2^53 precision test: 9007199254740992 -> +1 -> +2 -> +5 = exact delta 8
  SELECT yunbao.counter_agg(ts, v) INTO cs_i8
  FROM (VALUES
    ('2026-12-17 00:00+08'::timestamptz, 9007199254740992::bigint),
    ('2026-12-17 00:01+08',              9007199254740993::bigint),
    ('2026-12-17 00:02+08',              9007199254740995::bigint),
    ('2026-12-17 00:03+08',              9007199254741000::bigint)
  ) t(ts, v);
  d_i8 := yunbao.delta(cs_i8);
  IF d_i8 <> 8 THEN
    RAISE EXCEPTION 'exact >2^53 delta expected 8, got %', d_i8;
  END IF;

  -- 2. int4 overload dispatches cleanly to icounter_state (not float8)
  SELECT yunbao.counter_agg(ts, v) INTO cs_i4
  FROM (VALUES
    ('2026-12-17 00:00+08'::timestamptz, 100::int4),
    ('2026-12-17 00:01+08',              175::int4),
    ('2026-12-17 00:02+08',               25::int4) -- reset: +25 => total 100
  ) t(ts, v);
  d_i4 := yunbao.delta(cs_i4);
  IF d_i4 <> 100 OR yunbao.drops(cs_i4) <> 1 THEN
    RAISE EXCEPTION 'int4 counter mismatch: delta=% drops=%', d_i4, yunbao.drops(cs_i4);
  END IF;

  -- 3. float8 overload still dispatches to counter_state
  SELECT yunbao.counter_agg(ts, v) INTO cs_f8
  FROM (VALUES
    ('2026-12-17 00:00+08'::timestamptz, 1.5::float8),
    ('2026-12-17 00:01+08',              4.0::float8)
  ) t(ts, v);
  IF abs(yunbao.delta(cs_f8) - 2.5) > 1e-12 THEN
    RAISE EXCEPTION 'float8 overload regression: %', yunbao.delta(cs_f8);
  END IF;

  -- 4. 32-bit unsigned rollover + non-wrap reset on bigint
  SELECT yunbao.counter_agg(ts, v, 'reset', NULL, NULL,
                            4294967295::bigint, 1::bigint, 100000::bigint, 100000::bigint)
  INTO cs_wrap
  FROM (VALUES
    ('2026-12-17 00:01+08'::timestamptz, 4294966000::bigint),
    ('2026-12-17 00:02+08',              4294966800::bigint), -- +800
    ('2026-12-17 00:03+08',                     500::bigint), -- wrap: +495+1+500 = +996
    ('2026-12-17 00:04+08',                    1200::bigint), -- +700
    ('2026-12-17 00:05+08',                     300::bigint)  -- drop/reset: +300
  ) t(ts, v);
  IF yunbao.delta(cs_wrap) <> 2796
     OR yunbao.rollover_count(cs_wrap) <> 1
     OR yunbao.drops(cs_wrap) <> 1 THEN
    RAISE EXCEPTION 'bigint wrap mismatch: delta=% wraps=% drops=%',
      yunbao.delta(cs_wrap), yunbao.rollover_count(cs_wrap), yunbao.drops(cs_wrap);
  END IF;

  -- 5. rollup(icounter_state) with skip_identical & bridge
  WITH batches(b) AS (
    SELECT yunbao.counter_agg(ts, v, 'reset', NULL, tstzrange('2026-12-17 00:00+08', '2026-12-17 01:00+08', '[)'))
    FROM (VALUES ('2026-12-17 00:00+08'::timestamptz, 9007199254740992::bigint),
                 ('2026-12-17 00:30+08',              9007199254740995::bigint)) t(ts, v)
    UNION ALL
    -- duplicate batch
    SELECT yunbao.counter_agg(ts, v, 'reset', NULL, tstzrange('2026-12-17 00:00+08', '2026-12-17 01:00+08', '[)'))
    FROM (VALUES ('2026-12-17 00:00+08'::timestamptz, 9007199254740992::bigint),
                 ('2026-12-17 00:30+08',              9007199254740995::bigint)) t(ts, v)
    UNION ALL
    -- missing 01:00..02:00 bucket, bridged to 02:00..03:00
    SELECT yunbao.counter_agg(ts, v, 'reset', NULL, tstzrange('2026-12-17 02:00+08', '2026-12-17 03:00+08', '[)'))
    FROM (VALUES ('2026-12-17 02:00+08'::timestamptz, 9007199254740999::bigint),
                 ('2026-12-17 02:30+08',              9007199254741002::bigint)) t(ts, v)
  )
  SELECT yunbao.rollup(b, 'skip_identical', 'bridge') INTO cs_rolled FROM batches;

  IF yunbao.delta(cs_rolled) <> 10 THEN
    RAISE EXCEPTION 'icounter rollup bridge expected 10, got %', yunbao.delta(cs_rolled);
  END IF;

  -- 6. explain(icounter_state) fixed UTC
  ex := yunbao.explain(cs_i8);
  IF ex->>'type' <> 'icounter_state' OR ex->>'timezone' <> 'UTC' OR ex->>'delta' <> '8' THEN
    RAISE EXCEPTION 'explain(icounter_state) unexpected: %', ex;
  END IF;

  RAISE NOTICE 'ALL_46_ICOUNTER_PASSED';
END $$;
COMMIT;
