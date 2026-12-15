BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 37x_investigate.sql : investigate the two T-T06/T-T07 differences (read-only)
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
SELECT 'Apia ts mismatches by width/origin' AS id, w, o, count(*) FROM dstp p, (VALUES ('15 minutes'::interval), ('1 hour'), ('1 day'), ('1 week'), ('1 month'), ('2 days 12 hours')) w(w),
  (VALUES (NULL::timestamptz), ('2001-02-03 04:05:06.789+00')) o(o)
 WHERE p.tz = 'Pacific/Apia' AND time_bucket(w, p.ts, o, p.tz) IS DISTINCT FROM time_bucket_rs(w, p.ts, o, p.tz) GROUP BY 2, 3;
SELECT 'Apia examples' AS id, p.ts, w, o, time_bucket(w, p.ts, o, p.tz) plpgsql_tb, lower(time_bucket_range(w, p.ts, o, p.tz)) plpgsql_range_lower, time_bucket_rs(w, p.ts, o, p.tz) rs_tb, lower(time_bucket_range_rs(w, p.ts, o, p.tz)) rs_range_lower
FROM dstp p, (VALUES ('15 minutes'::interval), ('1 hour'), ('1 day'), ('1 week'), ('1 month'), ('2 days 12 hours')) w(w), (VALUES (NULL::timestamptz), ('2001-02-03 04:05:06.789+00')) o(o)
WHERE p.tz = 'Pacific/Apia' AND time_bucket(w, p.ts, o, p.tz) IS DISTINCT FROM time_bucket_rs(w, p.ts, o, p.tz) ORDER BY p.ts LIMIT 6;
SELECT 'origin infinity: both messages' AS id, v.w, v.extra, t.err(format('SELECT yunbao.time_bucket_range(%s, %L%s)', v.w, '2026-06-01 12:00+00', v.extra)) plpgsql,
  t.err(format('SELECT yunbao.time_bucket_range_rs(%s, %L%s)', v.w, '2026-06-01 12:00+00', v.extra)) rs,
  t.err(format('SELECT yunbao.time_bucket(%s, %L%s)', v.w, '2026-06-01 12:00+00', v.extra)) plpgsql_tb,
  t.err(format('SELECT yunbao.time_bucket_rs(%s, %L%s)', v.w, '2026-06-01 12:00+00', v.extra)) rs_tb
FROM (VALUES ($$'1 day'$$, $$, origin => 'infinity'$$), ($$'1 month'$$, $$, origin => 'infinity'$$), ($$'1 hour'$$, $$, origin => '-infinity'$$)) v(w, extra);
SELECT 'lc_messages' AS id, current_setting('lc_messages');
COMMIT;
