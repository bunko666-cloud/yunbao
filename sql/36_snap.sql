BEGIN;
SET LOCAL statement_timeout = '900s';
SET LOCAL temp_file_limit = '4GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 36_snap.sql : T-S01 snap hand cases, T-S02 snap on the T-B05 data (80 clean meters, TOU schedule A) vs nominal timestamps and truth
-- ===== T-S01 =====
CREATE TEMP TABLE h(t timestamptz, v float8) ON COMMIT DROP;
INSERT INTO h VALUES ('2026-01-01 10:00:00',0),('2026-01-01 10:14:58',1),('2026-01-01 10:30:00',2),('2026-01-01 10:37:30',2.5),('2026-01-01 10:44:59',3),('2026-01-01 10:45:01',3),('2026-01-01 11:00:30',4);
CREATE TEMP TABLE hs ON COMMIT DROP AS SELECT counter_series_agg(t, v, 'reset', NULL, '15 minutes', '2 minutes') s FROM h;
SELECT 'T-S01 points after snap' AS id, string_agg(substr(p->>'ts', 12, 8) || '=' || (p->>'val'), '  ' ORDER BY o) points,
  (SELECT explain(s)->'snap' FROM hs) snap_info, (SELECT snap_outliers(s) FROM hs) snap_outliers
FROM hs, jsonb_array_elements(explain(s)->'points') WITH ORDINALITY x(p, o);
SELECT 'T-S01 cases' AS id, c.case_, c.got, c.expected, c.got IS NOT DISTINCT FROM c.expected ok FROM (
  SELECT '10:14:58 -> 10:15 (nearest, not floor)' case_, (SELECT bool_or(p->>'ts' = '2026-01-01T10:15:00+08:00' AND p->>'val' = '1')::text FROM hs, jsonb_array_elements(explain(s)->'points') p) got, 'true' expected
  UNION ALL SELECT 'outlier 10:37:30 kept raw', (SELECT bool_or(p->>'ts' = '2026-01-01T10:37:30+08:00')::text FROM hs, jsonb_array_elements(explain(s)->'points') p), 'true'
  UNION ALL SELECT 'snap_outliers', (SELECT snap_outliers(s)::text FROM hs), '1'
  UNION ALL SELECT 'merged equal readings at 10:45', (SELECT (explain(s)->'snap'->>'merged') FROM hs), '1'
  UNION ALL SELECT 'n after snap', (SELECT (explain(s)->>'n') FROM hs), '6'
  UNION ALL SELECT 'usage 10:00-11:00 (snapped) = 4 - 0 at 11:00 -> 3.98...', (SELECT round(usage::numeric, 6)::text FROM hs, bucket_usage(s, '2026-01-01 10:00', '2026-01-01 11:00', '1 hour')), NULL
  UNION ALL SELECT 'usage 10:00-10:15 = 1 (reading moved onto the boundary)', (SELECT usage::text FROM hs, bucket_usage(s, '2026-01-01 10:00', '2026-01-01 10:15', '15 minutes')), '1'
  UNION ALL SELECT 'exact tie -> earlier grid point', (SELECT (explain(counter_series_agg(t, v, 'reset', NULL, '15 minutes', '10 minutes'))->'points'->0->>'ts') FROM (VALUES ('2026-01-01 10:07:30'::timestamptz, 1::float8)) z(t, v)), '2026-01-01T10:00:00+08:00'
  UNION ALL SELECT 'grid is absolute: Kolkata +05:30 10:14:58 -> 10:15', (SELECT (explain(counter_series_agg(t, v, 'reset', NULL, '15 minutes', '2 minutes'))->'points'->0->>'ts') FROM (VALUES ('2026-01-01 10:14:58+05:30'::timestamptz, 1::float8)) z(t, v)), '2026-01-01T12:45:00+08:00'
  UNION ALL SELECT 'both NULL = no snap (same text as 4-arg)', (SELECT (counter_series_agg(t, v, 'reset', NULL, NULL, NULL)::text = counter_series_agg(t, v, 'reset', NULL)::text)::text FROM h), 'true'
  UNION ALL SELECT 'tolerance 0: only exact grid readings stay, others outliers', (SELECT snap_outliers(counter_series_agg(t, v, 'reset', NULL, '15 minutes', '0'))::text FROM h WHERE t <> '2026-01-01 10:45:01'), '4'
) c;
SELECT 'T-S01 errors' AS id, v.id2, t.err(v.q) result FROM (VALUES
 ('conflict: same grid point, different values', $q$SELECT yunbao.counter_series_agg(t, v, 'reset', NULL, '15 minutes', '2 minutes') FROM (VALUES ('2026-01-01 10:59:59'::timestamptz, 8::float8), ('2026-01-01 11:00:01', 9)) z(t, v)$q$),
 ('conflict: same value, different epoch', $q$SELECT yunbao.counter_series_agg(t, v, 'reset', e, '15 minutes', '2 minutes') FROM (VALUES ('2026-01-01 10:59:59'::timestamptz, 8::float8, 1::bigint), ('2026-01-01 11:00:01', 8, 2)) z(t, v, e)$q$),
 ('only snap given', $q$SELECT yunbao.counter_series_agg(t, 1, 'reset', NULL, '15 minutes', NULL) FROM (VALUES ('2026-01-01 10:00'::timestamptz)) z(t)$q$),
 ('only tolerance given', $q$SELECT yunbao.counter_series_agg(t, 1, 'reset', NULL, NULL, '2 minutes') FROM (VALUES ('2026-01-01 10:00'::timestamptz)) z(t)$q$),
 ('snap 0', $q$SELECT yunbao.counter_series_agg(t, 1, 'reset', NULL, '0', '0') FROM (VALUES ('2026-01-01 10:00'::timestamptz)) z(t)$q$),
 ('snap with months', $q$SELECT yunbao.counter_series_agg(t, 1, 'reset', NULL, '1 month', '1 minute') FROM (VALUES ('2026-01-01 10:00'::timestamptz)) z(t)$q$),
 ('negative tolerance', $q$SELECT yunbao.counter_series_agg(t, 1, 'reset', NULL, '15 minutes', '-1 minute') FROM (VALUES ('2026-01-01 10:00'::timestamptz)) z(t)$q$),
 ('snap differs within a group', $q$SELECT yunbao.counter_series_agg(t, 1, 'reset', NULL, s, '1 minute') FROM (VALUES ('2026-01-01 10:00'::timestamptz, '15 minutes'::interval), ('2026-01-01 11:00', '5 minutes')) z(t, s)$q$)) v(id2, q);
-- ===== T-S02 =====
CREATE TEMP TABLE sched_rule (daytype text, period text, m_from int, m_to int) ON COMMIT DROP;
INSERT INTO sched_rule VALUES ('wd','off',0,360),('wd','half',360,660),('wd','off',660,840),('wd','half',840,1440),
 ('sat','off',0,360),('sat','half_sat',360,660),('sat','off',660,840),('sat','half_sat',840,1440),('sun','off',0,1440);
CREATE TEMP TABLE inst_raw ON COMMIT DROP AS
SELECT sr.period, (x.d + sr.m_from * interval '1 minute') AT TIME ZONE 'Asia/Taipei' AS t0, (x.d + sr.m_to * interval '1 minute') AT TIME ZONE 'Asia/Taipei' AS t1
FROM (SELECT d0::date AS d FROM generate_series(DATE '2026-10-16', DATE '2026-12-14', interval '1 day') g(d0)) x
JOIN sched_rule sr ON sr.daytype = CASE extract(isodow FROM x.d) WHEN 7 THEN 'sun' WHEN 6 THEN 'sat' ELSE 'wd' END;
CREATE TEMP TABLE inst ON COMMIT DROP AS
WITH o AS (SELECT *, CASE WHEN lag(period) OVER w = period AND lag(t1) OVER w = t0 AND to_char(lag(t0) OVER w,'YYYY-MM') = to_char(t0,'YYYY-MM') THEN 0 ELSE 1 END AS nw
           FROM inst_raw WINDOW w AS (ORDER BY t0)),
 i AS (SELECT *, sum(nw) OVER (ORDER BY t0) AS grp FROM o)
SELECT grp::int AS inst_id, min(period) AS period, min(t0) AS t0, max(t1) AS t1,
  (round(extract(epoch FROM min(t0) - TIMESTAMPTZ '2026-10-16 00:00+08') / 900.0))::int AS r0,
  (round(extract(epoch FROM max(t1) - TIMESTAMPTZ '2026-10-16 00:00+08') / 900.0))::int AS r1
FROM i GROUP BY grp;
CREATE TEMP TABLE clean ON COMMIT DROP AS SELECT meter_id FROM m.mclass WHERE cls = 'clean';
CREATE TEMP TABLE rngs ON COMMIT DROP AS SELECT array_agg(tstzrange(t0, t1) ORDER BY inst_id) AS a FROM inst;
CREATE TEMP TABLE r ON COMMIT DROP AS SELECT rd.meter_id, rd.ts, rd.nom, rd.r, rd.kwh FROM m.rd JOIN clean USING (meter_id);
ANALYZE r;
SELECT 'T-S02 jitter of the data' AS id, count(*) readings, min(extract(epoch FROM ts - nom)) min_jitter_s, max(extract(epoch FROM ts - nom)) max_jitter_s FROM r;
CREATE TEMP TABLE ss ON COMMIT DROP AS
SELECT meter_id, counter_series_agg(ts, kwh, 'reset', NULL, '15 minutes', '2 minutes') s_snap, counter_series_agg(nom, kwh) s_nom, counter_series_agg(ts, kwh) s_act FROM r GROUP BY 1;
SELECT 'T-S02 snapped timestamps vs nominal' AS id, count(*) meters,
  sum((explain(s_snap)->'snap'->>'snapped')::bigint) snapped, sum(snap_outliers(s_snap)) outliers, sum((explain(s_snap)->'snap'->>'merged')::bigint) merged,
  count(*) FILTER (WHERE explain(s_snap)->'points' <> explain(s_nom)->'points') meters_points_differ,
  count(*) FILTER (WHERE (s_snap::text::jsonb - '{snap_us,snap_tolerance_us,snapped,snap_outliers,snap_merged}'::text[]) <> (s_nom::text::jsonb - '{snap_us,snap_tolerance_us,snapped,snap_outliers,snap_merged}'::text[])) meters_state_differ
FROM ss;
CREATE TEMP TABLE u ON COMMIT DROP AS
SELECT ss.meter_id, a.idx inst_id, a.usage u_snap, a.status st_snap, b.usage u_nom, b.status st_nom, c.usage u_act
FROM ss CROSS JOIN LATERAL bucket_usage(ss.s_snap, (SELECT a FROM rngs), '15 minutes') a
JOIN LATERAL bucket_usage(ss.s_nom, (SELECT a FROM rngs), '15 minutes') b ON b.idx = a.idx
JOIN LATERAL bucket_usage(ss.s_act, (SELECT a FROM rngs), '20 minutes') c ON c.idx = a.idx;
CREATE TEMP TABLE tru ON COMMIT DROP AS
SELECT c.meter_id, i.inst_id, (SELECT sum(k.e) FROM m.truth_kw15 k WHERE k.meter_id = c.meter_id AND k.s >= i.r0 AND k.s < i.r1) AS e,
  EXISTS (SELECT 1 FROM r WHERE r.meter_id = c.meter_id AND r.r = i.r0) AND EXISTS (SELECT 1 FROM r WHERE r.meter_id = c.meter_id AND r.r = i.r1) AS bnd_ok
FROM clean c CROSS JOIN inst i;
SELECT 'T-S02 snap vs nominal (bucket_usage over schedule A instances)' AS id, count(*) rows_, max(abs(u_snap - u_nom)) max_abs_diff, count(*) FILTER (WHERE st_snap <> st_nom) status_differ FROM u;
SELECT 'T-S02 vs truth' AS id, t.bnd_ok, count(*) rows_, max(abs(u.u_snap - t.e)) snap_max_abs_err, round(avg(abs(u.u_snap - t.e))::numeric, 6) snap_avg_abs_err,
  max(abs(u.u_act - t.e)) raw_ts_max_abs_err, round(avg(abs(u.u_act - t.e))::numeric, 6) raw_ts_avg_abs_err
FROM u JOIN tru t USING (meter_id, inst_id) GROUP BY 2 ORDER BY 2 DESC;
COMMIT;
