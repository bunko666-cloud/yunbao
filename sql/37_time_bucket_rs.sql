BEGIN;
SET LOCAL statement_timeout = '900s';
SET LOCAL temp_file_limit = '4GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 37_time_bucket_rs.sql : T-T05 grid (Rust vs plpgsql, vs date_trunc/date_bin), T-T06 DST points over 8 zones, T-T07 errors and NULLs, yb_tz_transitions examples
-- functional comparison only (no timing)
-- ===== T-T05 =====
CREATE TEMP TABLE tsx ON COMMIT DROP AS SELECT generate_series('2026-01-01 00:00+00'::timestamptz, '2027-01-01 00:00+00', interval '37 minutes 13 seconds') AS ts;
CREATE TEMP TABLE wz(w interval, unit text) ON COMMIT DROP;
INSERT INTO wz VALUES ('1 hour','hour'),('1 day','day'),('1 week','week'),('1 month','month'),('3 months','quarter'),('1 year','year');
SELECT 'T-T05 grid Rust vs plpgsql (timestamptz and tstzrange)' AS id, z.tz, count(*) n,
  count(*) FILTER (WHERE time_bucket(w.w, x.ts, tz => z.tz) IS DISTINCT FROM time_bucket_rs(w.w, x.ts, tz => z.tz)) ts_mismatch,
  count(*) FILTER (WHERE time_bucket_range(w.w, x.ts, tz => z.tz) IS DISTINCT FROM time_bucket_range_rs(w.w, x.ts, tz => z.tz)) range_mismatch,
  count(*) FILTER (WHERE time_bucket_rs(w.w, x.ts, tz => z.tz) <> date_trunc(w.unit, x.ts, z.tz)) rs_vs_date_trunc
FROM tsx x CROSS JOIN wz w CROSS JOIN (VALUES ('Asia/Taipei'), ('America/New_York'), ('Europe/London')) z(tz) GROUP BY 2 ORDER BY 2;
SELECT 'T-T05 origin variants and session TimeZone' AS id, count(*) n,
  count(*) FILTER (WHERE time_bucket_range(w, x.ts, o) IS DISTINCT FROM time_bucket_range_rs(w, x.ts, o)) mismatch_session_tz,
  count(*) FILTER (WHERE time_bucket_range(w, x.ts, o, 'Asia/Kolkata') IS DISTINCT FROM time_bucket_range_rs(w, x.ts, o, 'Asia/Kolkata')) mismatch_kolkata
FROM tsx x, (VALUES ('15 minutes'::interval), ('1 day'), ('1 week'), ('1 month'), ('2 days 12 hours'), ('90 minutes')) w(w),
  (VALUES (NULL::timestamptz), ('2001-02-03 04:05:06.789+00'), ('2026-01-15 06:00+08')) o(o);
SELECT 'T-T05 15 min vs date_bin, 1 day vs date_trunc on meter readings' AS id, count(*) n,
  count(*) FILTER (WHERE time_bucket_rs('15 minutes', ts) <> date_bin('15 minutes', ts, '2000-01-03 00:00+08')) mismatch_15min,
  count(*) FILTER (WHERE time_bucket_rs('1 day', ts) <> date_trunc('day', ts)) mismatch_1day
FROM m.reading_15m WHERE meter_id <= 10;
-- ===== T-T06 =====
CREATE TEMP TABLE dstp ON COMMIT DROP AS
        WITH z(tz, a, b) AS (VALUES ('Asia/Taipei','1973-01-01 00:00+00'::timestamptz,'1977-01-01 00:00+00'::timestamptz),
               ('Europe/Berlin','2025-01-01 00:00+00','2028-01-01 00:00+00'), ('America/New_York','2025-01-01 00:00+00','2028-01-01 00:00+00'),
               ('Australia/Sydney','2025-01-01 00:00+00','2028-01-01 00:00+00'), ('Australia/Lord_Howe','2025-01-01 00:00+00','2028-01-01 00:00+00'),
               ('Pacific/Apia','2011-01-01 00:00+00','2013-01-01 00:00+00'), ('Africa/Casablanca','2025-01-01 00:00+00','2028-01-01 00:00+00'),
               ('UTC','2026-01-01 00:00+00','2027-01-01 00:00+00')),
        s AS (SELECT z.tz, g AS t, (g AT TIME ZONE z.tz) - (g AT TIME ZONE 'UTC') AS off FROM z, generate_series(z.a, z.b, interval '30 minutes') g),
        tr AS (SELECT tz, date_trunc('hour', t) AS h FROM (SELECT tz, t, off, lag(off) OVER (PARTITION BY tz ORDER BY t) lo FROM s) q WHERE off <> lo
               UNION ALL SELECT 'UTC', '2026-03-29 01:00+00'),
        g AS (SELECT tr.tz, tr.h, x AS ts FROM tr, generate_series(tr.h - interval '36 hours', tr.h + interval '36 hours', interval '7 minutes 30 seconds') x)
        SELECT tz, h, ts FROM g
        UNION SELECT tz, NULL, ts + d FROM g, (VALUES (interval '1 second'), (interval '-1 second'), (interval '1 microsecond'), (interval '-1 microsecond')) e(d)
          WHERE extract(minute FROM ts) IN (0, 30) AND extract(second FROM ts) = 0;
SELECT 'T-T06 DST points' AS id, count(*) points, count(DISTINCT (tz, h)) FILTER (WHERE h IS NOT NULL) transitions, count(DISTINCT tz) zones FROM dstp;
SELECT 'T-T06 Rust vs plpgsql at DST transitions' AS id, p.tz, count(*) comparisons,
  count(*) FILTER (WHERE time_bucket_range(w, p.ts, o, p.tz) IS DISTINCT FROM time_bucket_range_rs(w, p.ts, o, p.tz)) range_mismatch,
  count(*) FILTER (WHERE time_bucket(w, p.ts, o, p.tz) IS DISTINCT FROM time_bucket_rs(w, p.ts, o, p.tz)) ts_mismatch
FROM dstp p, (VALUES ('15 minutes'::interval), ('1 hour'), ('1 day'), ('1 week'), ('1 month'), ('2 days 12 hours')) w(w),
  (VALUES (NULL::timestamptz), ('2001-02-03 04:05:06.789+00')) o(o)
GROUP BY 2 ORDER BY 2;
SELECT 'T-T06 order independence (random row order)' AS id, count(*) n, count(*) FILTER (WHERE a IS DISTINCT FROM b) mismatch FROM (
  SELECT time_bucket_range_rs('1 day', p.ts, NULL, p.tz) a, time_bucket_range('1 day', p.ts, NULL, p.tz) b FROM (SELECT * FROM dstp ORDER BY md5(ts::text || tz)) p) q;
-- ===== T-T07 =====
SELECT 'T-T07 errors identical' AS id, v.w, v.extra, t.err(format('SELECT yunbao.time_bucket_range(%s, %L%s)', v.w, '2026-06-01 12:00+00', v.extra)) plpgsql,
  t.err(format('SELECT yunbao.time_bucket_range(%s, %L%s)', v.w, '2026-06-01 12:00+00', v.extra)) = t.err(format('SELECT yunbao.time_bucket_range_rs(%s, %L%s)', v.w, '2026-06-01 12:00+00', v.extra)) same
FROM (VALUES ($$'1 month 1 day'$$, ''), ($$'0'$$, ''), ($$'-1 day'$$, ''), ($$'-1 month'$$, ''), ($$'1 day -1 hour'$$, ''), ($$'-15 minutes'$$, ''),
  ($$'1 day'$$, $$, tz => 'Mars/Olympus'$$), ($$'1 month'$$, $$, tz => 'Mars/Olympus'$$), ($$'1 hour'$$, $$, tz => 'Mars/Olympus'$$),
  ($$'1 hour'$$, $$, origin => '2026-01-01', tz => 'Mars/Olympus'$$), ($$'1 day'$$, $$, origin => 'infinity'$$), ($$'1 month'$$, $$, origin => 'infinity'$$), ($$'1 hour'$$, $$, origin => '-infinity'$$)) v(w, extra);
SELECT 'T-T07 infinite ts and NULLs' AS id,
  t.err($q$SELECT yunbao.time_bucket('1 day', 'infinity'::timestamptz)$q$) = t.err($q$SELECT yunbao.time_bucket_rs('1 day', 'infinity'::timestamptz)$q$) inf_same,
  t.err($q$SELECT yunbao.time_bucket_rs('1 day', 'infinity'::timestamptz)$q$) inf_msg,
  time_bucket_rs(NULL, now()) IS NULL AND time_bucket_rs('1 day', NULL) IS NULL AND time_bucket_range_rs(NULL, NULL) IS NULL AND time_bucket_rs('1 day', now(), NULL, NULL) IS NOT NULL nulls_ok;
SELECT 'T-T07 volatility / parallel' AS id, p.proname, p.provolatile, p.proparallel FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
 WHERE n.nspname = 'yunbao' AND p.proname IN ('time_bucket', 'time_bucket_range', 'time_bucket_rs', 'time_bucket_range_rs', 'yb_tz_transitions') ORDER BY 2;
-- ===== yb_tz_transitions examples =====
SELECT 'yb_tz_transitions' AS id, v.label, j->>'path' path, j->>'irregular' irregular, jsonb_array_length(j->'transitions') n_transitions,
  j->>'offset_at_from_s' off_from_s, j->>'offset_at_to_s' off_to_s, j->>'scanned_days' scanned_days, j->>'pg_offset_calls' pg_offset_calls, left((j->'transitions')::text, 200) first_transitions
FROM (VALUES ('Berlin 2026-01-15 -> 2027-01-15 (equal endpoints)', 'Europe/Berlin', '2026-01-15 00:00+00'::timestamptz, '2027-01-15 00:00+00'::timestamptz),
  ('Taipei 1974-1975 (historic DST)', 'Asia/Taipei', '1974-01-01 00:00+00', '1976-01-01 00:00+00'),
  ('Apia 2011 (skipped 2011-12-30)', 'Pacific/Apia', '2011-06-01 00:00+00', '2012-06-01 00:00+00'),
  ('Taipei 2000-2030 (no transitions)', 'Asia/Taipei', '2000-01-01 00:00+00', '2030-01-01 00:00+00'),
  ('New York 1800-2026 (> 200 years)', 'America/New_York', '1800-01-01 00:00+00', '2026-01-01 00:00+00')) v(label, tz, a, b)
CROSS JOIN LATERAL (SELECT yb_tz_transitions(v.tz, v.a, v.b) j) q;
SELECT 'Apia 2011-12-30 does not exist (Rust = plpgsql)' AS id, time_bucket_range_rs('1 day', '2011-12-31 12:00+14', NULL, 'Pacific/Apia') rs, time_bucket_range('1 day', '2011-12-31 12:00+14', NULL, 'Pacific/Apia') plpgsql,
  time_bucket_range_rs('1 day', '2011-12-29 12:00-10', NULL, 'Pacific/Apia') rs_29th;
COMMIT;
