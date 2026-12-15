BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '2GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 21_time_bucket.sql : T-T01 hand cases (Taipei, New York DST, Kolkata), T-T02 vs date_trunc/date_bin, T-T03 ranges, T-T04 errors
CREATE TEMP TABLE hc(id text, got timestamptz, expected timestamptz) ON COMMIT DROP;
INSERT INTO hc VALUES
('Taipei 1 day', time_bucket('1 day','2026-12-16 02:30+08'), '2026-12-16 00:00+08'),
('Taipei 1 day (UTC is previous day)', time_bucket('1 day','2026-12-16 07:59+08'), '2026-12-16 00:00+08'),
('Taipei 1 week -> Monday', time_bucket('1 week','2026-12-16 02:30+08'), '2026-12-14 00:00+08'),
('Taipei 1 week, Sunday 23:59', time_bucket('1 week','2026-12-20 23:59+08'), '2026-12-14 00:00+08'),
('Taipei 1 week, Monday 00:00', time_bucket('1 week','2026-12-21 00:00+08'), '2026-12-21 00:00+08'),
('Taipei 1 month (UTC is Nov 30)', time_bucket('1 month','2026-12-01 03:00+08'), '2026-12-01 00:00+08'),
('Taipei 1 month, last second', time_bucket('1 month','2026-11-30 23:59:59+08'), '2026-11-01 00:00+08'),
('Taipei 3 months = quarter', time_bucket('3 months','2026-11-15 12:00+08'), '2026-10-01 00:00+08'),
('Taipei 1 year', time_bucket('1 year','2026-12-16 02:30+08'), '2026-01-01 00:00+08'),
('Taipei 15 minutes', time_bucket('15 minutes','2026-12-16 02:44:59+08'), '2026-12-16 02:30+08'),
('origin 06:00, 1 day', time_bucket('1 day','2026-12-16 02:30+08', origin => '2026-01-01 06:00+08'), '2026-12-15 06:00+08'),
('origin day 15, 1 month', time_bucket('1 month','2026-12-10 00:00+08', origin => '2026-01-15 00:00+08'), '2026-11-15 00:00+08'),
('NY 1 day, spring-forward day', time_bucket('1 day','2026-03-08 12:00-04', tz => 'America/New_York'), '2026-03-08 00:00-05'),
('NY 1 day, fall-back day', time_bucket('1 day','2026-11-01 23:00-05', tz => 'America/New_York'), '2026-11-01 00:00-04'),
('NY 1 hour, 01:30 EDT', time_bucket('1 hour','2026-11-01 01:30-04', tz => 'America/New_York'), '2026-11-01 01:00-04'),
('NY 1 hour, 01:30 EST (repeated hour)', time_bucket('1 hour','2026-11-01 01:30-05', tz => 'America/New_York'), '2026-11-01 01:00-05'),
('NY 1 month (UTC is Dec 1)', time_bucket('1 month','2026-12-01 03:00+00', tz => 'America/New_York'), '2026-11-01 00:00-04'),
('NY 1 week across fall-back', time_bucket('1 week','2026-11-03 12:00-05', tz => 'America/New_York'), '2026-11-02 00:00-05'),
('NY 1 week containing fall-back', time_bucket('1 week','2026-11-01 12:00-05', tz => 'America/New_York'), '2026-10-26 00:00-04'),
('Kolkata 1 hour (+05:30)', time_bucket('1 hour','2026-12-16 10:45+05:30', tz => 'Asia/Kolkata'), '2026-12-16 10:00+05:30'),
('24 hours is absolute (NY spring)', time_bucket('24 hours','2026-03-09 12:00-04', tz => 'America/New_York'), '2026-03-09 01:00-04');
SELECT 'T-T01' AS t, id, got, expected, got = expected AS ok FROM hc;
SELECT 'T-T01 summary' AS t, count(*) n, count(*) FILTER (WHERE got = expected) ok FROM hc;
-- T-T03 ranges
SELECT 'T-T03' AS t, id, r, upper(r) - lower(r) AS len, ok FROM (VALUES
 ('NY spring-forward day = 23h', time_bucket_range('1 day','2026-03-08 12:00-04', tz => 'America/New_York')),
 ('NY fall-back day = 25h', time_bucket_range('1 day','2026-11-01 12:00-05', tz => 'America/New_York')),
 ('NY week with fall-back = 7 days 1h', time_bucket_range('1 week','2026-11-01 12:00-05', tz => 'America/New_York')),
 ('Taipei Feb 2026 = 28 days', time_bucket_range('1 month','2026-02-10 00:00+08')),
 ('Taipei 15 min', time_bucket_range('15 minutes','2026-12-16 02:44:59+08'))) v(id, r)
 CROSS JOIN LATERAL (SELECT CASE id WHEN 'NY spring-forward day = 23h' THEN upper(r)-lower(r) = interval '23 hours'
   WHEN 'NY fall-back day = 25h' THEN upper(r)-lower(r) = interval '25 hours'
   WHEN 'NY week with fall-back = 7 days 1h' THEN upper(r)-lower(r) = interval '169 hours'
   WHEN 'Taipei Feb 2026 = 28 days' THEN upper(r)-lower(r) = interval '672 hours'
   ELSE upper(r)-lower(r) = interval '15 minutes' END AS ok) c;
-- T-T02 bulk vs date_trunc / date_bin
CREATE TEMP TABLE tsx ON COMMIT DROP AS SELECT generate_series('2026-01-01 00:00+00'::timestamptz, '2027-01-01 00:00+00', interval '37 minutes 13 seconds') AS ts;
CREATE TEMP TABLE wz(w interval, unit text) ON COMMIT DROP;
INSERT INTO wz VALUES ('1 hour','hour'),('1 day','day'),('1 week','week'),('1 month','month'),('3 months','quarter'),('1 year','year');
CREATE TEMP TABLE cmp ON COMMIT DROP AS
SELECT z.tz, w.unit, x.ts, time_bucket(w.w, x.ts, tz => z.tz) AS yb, date_trunc(w.unit, x.ts, z.tz) AS pg, time_bucket_range(w.w, x.ts, tz => z.tz) AS r
FROM tsx x CROSS JOIN wz w CROSS JOIN (VALUES ('Asia/Taipei'), ('America/New_York'), ('Europe/London')) z(tz);
SELECT 'T-T02 vs date_trunc' AS t, tz, unit, count(*) n, count(*) FILTER (WHERE yb <> pg) mismatch,
  count(*) FILTER (WHERE NOT (lower(r) <= ts AND ts < upper(r))) ts_not_in_range,
  count(*) FILTER (WHERE lower(r) <> yb) lower_ne_bucket
FROM cmp GROUP BY 1, 2, 3 ORDER BY 2, 3;
SELECT 'T-T02 mismatch detail' AS t, tz, unit, ts, yb, pg FROM cmp WHERE yb <> pg ORDER BY ts LIMIT 10;
SELECT 'T-T03 upper is next bucket start' AS t, count(*) n, count(*) FILTER (WHERE time_bucket(w.w, upper(c.r), tz => c.tz) <> upper(c.r)) mismatch
FROM cmp c JOIN wz w USING (unit);
SELECT 'T-T02 15 min vs date_bin (Taipei)' AS t, count(*) n, count(*) FILTER (WHERE time_bucket('15 minutes', ts) <> date_bin('15 minutes', ts, '2000-01-03 00:00+08')) mismatch FROM tsx;
SELECT 'T-T02 meter readings 1 day vs date_trunc (Taipei)' AS t, count(*) n, count(*) FILTER (WHERE time_bucket('1 day', ts) <> date_trunc('day', ts)) mismatch FROM m.reading_15m WHERE meter_id <= 10;
-- T-T04 errors
SELECT 'T-T04' AS t, id, t.err(q) AS result FROM (VALUES
 ('mixed months+days', $q$SELECT yunbao.time_bucket('1 month 1 day', now())$q$),
 ('zero width', $q$SELECT yunbao.time_bucket('0', now())$q$),
 ('negative days', $q$SELECT yunbao.time_bucket('-1 day', now())$q$),
 ('negative months', $q$SELECT yunbao.time_bucket('-1 month', now())$q$),
 ('infinite ts', $q$SELECT yunbao.time_bucket('1 day', 'infinity'::timestamptz)$q$),
 ('bad tz', $q$SELECT yunbao.time_bucket('1 day', now(), tz => 'Mars/Olympus')$q$)) v(id, q);
SELECT 'T-T04 NULL in -> NULL' AS t, time_bucket(NULL, now()) IS NULL AND time_bucket('1 day', NULL) IS NULL AS ok;
COMMIT;
