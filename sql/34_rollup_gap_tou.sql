BEGIN;
SET LOCAL statement_timeout = '900s';
SET LOCAL temp_file_limit = '4GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
\x off
-- 34_rollup_gap_tou.sql : T-C15 bucket range hand cases, T-C16 TOU schedules A/B/C (80 clean meters), T-C17 parallel rollup with new args
-- ===== T-C15 hand =====
CREATE TEMP TABLE h(k text, b tstzrange, t timestamptz, v float8) ON COMMIT DROP;
INSERT INTO h VALUES
 ('s1','[2026-01-01 00:00,2026-01-01 01:00)','2026-01-01 00:00',0), ('s1','[2026-01-01 00:00,2026-01-01 01:00)','2026-01-01 00:45',6),
 ('s2','[2026-01-01 01:00,2026-01-01 02:00)','2026-01-01 01:00',8), ('s2','[2026-01-01 01:00,2026-01-01 02:00)','2026-01-01 01:45',10),
 ('s3','[2026-01-01 03:00,2026-01-01 04:00)','2026-01-01 03:00',20), ('s3','[2026-01-01 03:00,2026-01-01 04:00)','2026-01-01 03:45',25);
CREATE TEMP TABLE hs ON COMMIT DROP AS SELECT k, counter_agg(t, v, 'reset', NULL, b) cs, counter_agg(t, v) cs_nob FROM h GROUP BY k;
SELECT 'T-C15 v2 format' AS id, cs::text FROM hs WHERE k = 's1';
SELECT 'T-C15 cases' AS id, c.case_, c.got, c.expected, c.got IS NOT DISTINCT FROM c.expected AS ok FROM (
  SELECT 'adjacent s1+s2 delta' case_, (SELECT delta(rollup(cs)) FROM hs WHERE k IN ('s1','s2'))::text got, '10' expected
  UNION ALL SELECT 'adjacent = no-bucket result', (SELECT delta(rollup(cs_nob)) FROM hs WHERE k IN ('s1','s2'))::text, '10'
  UNION ALL SELECT 'adjacent bucket_range', (SELECT bucket_range(rollup(cs))::text FROM hs WHERE k IN ('s1','s2')), '["2026-01-01 00:00:00+08","2026-01-01 02:00:00+08")'
  UNION ALL SELECT 'gap: default error', (SELECT CASE WHEN t.err($q$SELECT yunbao.rollup(cs) FROM hs WHERE true$q$) LIKE 'ERROR: yunbao: counter states are not adjacent%' THEN 'ERROR not adjacent' END), 'ERROR not adjacent'
  UNION ALL SELECT 'gap: bridge delta', (SELECT delta(rollup(cs, NULL, 'bridge')) FROM hs)::text, '25'
  UNION ALL SELECT 'gap: bridge = v0.2 no-bucket rollup', (SELECT delta(rollup(cs_nob)) FROM hs)::text, '25'
  UNION ALL SELECT 'gap: skip delta', (SELECT delta(rollup(cs, NULL, 'skip')) FROM hs)::text, '15'
  UNION ALL SELECT 'gap: skip skipped_gaps', (SELECT skipped_gaps(rollup(cs, NULL, 'skip')) FROM hs)::text, '1'
  UNION ALL SELECT 'gap: skip n', (SELECT num_points(rollup(cs, NULL, 'skip')) FROM hs)::text, '6'
  UNION ALL SELECT 'gap: skip bucket_range', (SELECT bucket_range(rollup(cs, NULL, 'skip'))::text FROM hs), '["2026-01-01 00:00:00+08","2026-01-01 04:00:00+08")'
  UNION ALL SELECT 'gap: error message names both buckets and both options', t.err($q$SELECT yunbao.rollup(cs) FROM hs$q$), 'ERROR: yunbao: counter states are not adjacent: bucket [2026-01-01T01:00:00+08:00, 2026-01-01T02:00:00+08:00) is followed by bucket [2026-01-01T03:00:00+08:00, 2026-01-01T04:00:00+08:00) (gap of 3600 s); use rollup(state, NULL, ''bridge'') to count the usage inside the gap or rollup(state, NULL, ''skip'') to leave it out'
  UNION ALL SELECT 'rollup of a skip result with the next adjacent state', (SELECT delta(rollup(x, NULL, 'error')) FROM (SELECT rollup(cs, NULL, 'skip') x FROM hs UNION ALL
      SELECT counter_agg(t, v, 'reset', NULL, '[2026-01-01 04:00,2026-01-01 05:00)') FROM (VALUES ('2026-01-01 04:00'::timestamptz, 26::float8), ('2026-01-01 04:30', 30)) z(t, v)) q)::text, '20'
  UNION ALL SELECT 'closed interval: boundary reading in both states', (SELECT delta(r)::text || ' n=' || num_points(r) FROM (SELECT rollup(cs) r FROM (
      SELECT counter_agg(t, v, 'reset', NULL, '[2026-01-01 00:00,2026-01-01 01:00)') cs FROM (VALUES ('2026-01-01 00:00'::timestamptz, 0::float8), ('2026-01-01 01:00', 8)) a(t, v)
      UNION ALL SELECT counter_agg(t, v, 'reset', NULL, '[2026-01-01 01:00,2026-01-01 02:00)') FROM (VALUES ('2026-01-01 01:00'::timestamptz, 8::float8), ('2026-01-01 02:00', 11)) b(t, v)) z) q), '11 n=3'
  UNION ALL SELECT 'NULL bucket = no bucket', (SELECT bucket_range(counter_agg(t, v, 'reset', NULL, NULL)) IS NULL FROM h WHERE k = 's1')::text, 'true'
  UNION ALL SELECT 'v1 text + v2 (bucket) bridges like v0.2', (SELECT delta(rollup(s))::text || ' v=' || (rollup(s)::text::jsonb->>'v') || ' range=' || coalesce(bucket_range(rollup(s))::text, 'NULL') FROM (
      SELECT '{"v":1,"policy":"reset","n":2,"first_ts":0,"first_val":1.0,"first_epoch":null,"last_ts":900000000,"last_val":3.0,"last_epoch":null,"delta":2.0,"drops":0,"epoch_changes":0}'::counter_state s
      UNION ALL SELECT counter_agg(t, v, 'reset', NULL, '[2000-01-01 11:00+08,2000-01-01 12:00+08)') FROM (VALUES ('2000-01-01 11:00+08'::timestamptz, 10::float8), ('2000-01-01 11:15+08', 11)) x(t, v)) z), '10 v=2 range=NULL'
) c;
SELECT 'T-C15 errors' AS id, v.id2, t.err(v.q) result FROM (VALUES
 ('reading outside bucket', $q$SELECT yunbao.counter_agg(t, 1, 'reset', NULL, '[2026-01-01 00:00,2026-01-01 01:00)') FROM (VALUES ('2026-01-01 01:00:01'::timestamptz)) x(t)$q$),
 ('closed bucket []', $q$SELECT yunbao.counter_agg(t, 1, 'reset', NULL, '[2026-01-01 00:00,2026-01-01 01:00]') FROM (VALUES ('2026-01-01 00:10'::timestamptz)) x(t)$q$),
 ('empty bucket', $q$SELECT yunbao.counter_agg(t, 1, 'reset', NULL, 'empty') FROM (VALUES ('2026-01-01 00:10'::timestamptz)) x(t)$q$),
 ('infinite bucket', $q$SELECT yunbao.counter_agg(t, 1, 'reset', NULL, '[2026-01-01 00:00,)') FROM (VALUES ('2026-01-01 00:10'::timestamptz)) x(t)$q$),
 ('bucket differs in group', $q$SELECT yunbao.counter_agg(t, 1, 'reset', NULL, b) FROM (VALUES ('2026-01-01 00:10'::timestamptz, '[2026-01-01 00:00,2026-01-01 01:00)'::tstzrange), ('2026-01-01 00:20', '[2026-01-01 00:00,2026-01-01 02:00)')) x(t, b)$q$),
 ('unknown gap mode', $q$SELECT yunbao.rollup(cs, NULL, 'jump') FROM hs$q$),
 ('version 3', $q$SELECT yunbao.delta('{"v":3,"policy":"reset","n":1,"first_ts":0,"first_val":1.0,"first_epoch":null,"last_ts":0,"last_val":1.0,"last_epoch":null,"delta":0.0,"drops":0,"epoch_changes":0}'::yunbao.counter_state)$q$)) v(id2, q);
-- ===== T-C16 TOU A/B/C (same instance construction as the toolkit project's sql/50 section 2) =====
CREATE TEMP TABLE sched_rule (schedule text, rule_id int, daytype text, period text, m_from int, m_to int) ON COMMIT DROP;
INSERT INTO sched_rule VALUES
 ('A',1,'wd','off',0,360),('A',2,'wd','half',360,660),('A',3,'wd','off',660,840),('A',4,'wd','half',840,1440),
 ('A',5,'sat','off',0,360),('A',6,'sat','half_sat',360,660),('A',7,'sat','off',660,840),('A',8,'sat','half_sat',840,1440),('A',9,'sun','off',0,1440),
 ('B',1,'wd','off',0,540),('B',2,'wd','half',540,960),('B',3,'wd','peak',960,1320),('B',4,'wd','half',1320,1440),
 ('B',5,'sat','off',0,540),('B',6,'sat','half_sat',540,1440),('B',7,'sun','off',0,1440),
 ('C',1,'wd','off',0,930),('C',2,'wd','peak',930,1290),('C',3,'wd','off',1290,1440),
 ('C',4,'sat','off',0,930),('C',5,'sat','half_sat',930,1290),('C',6,'sat','off',1290,1440),('C',7,'sun','off',0,1440);
CREATE TEMP TABLE inst_raw ON COMMIT DROP AS
SELECT sr.schedule, sr.period, (x.d + sr.m_from * interval '1 minute') AT TIME ZONE 'Asia/Taipei' AS t0, (x.d + sr.m_to * interval '1 minute') AT TIME ZONE 'Asia/Taipei' AS t1
FROM (SELECT d0::date AS d FROM generate_series(DATE '2026-10-16', DATE '2026-12-14', interval '1 day') g(d0)) x
JOIN sched_rule sr ON sr.daytype = CASE extract(isodow FROM x.d) WHEN 7 THEN 'sun' WHEN 6 THEN 'sat' ELSE 'wd' END;
CREATE TEMP TABLE inst ON COMMIT DROP AS
WITH o AS (SELECT *, to_char(t0,'YYYY-MM') AS mon,
             CASE WHEN lag(period) OVER w = period AND lag(t1) OVER w = t0 AND to_char(lag(t0) OVER w,'YYYY-MM') = to_char(t0,'YYYY-MM') THEN 0 ELSE 1 END AS nw
           FROM inst_raw WINDOW w AS (PARTITION BY schedule ORDER BY t0)),
 i AS (SELECT *, sum(nw) OVER (PARTITION BY schedule ORDER BY t0) AS grp FROM o)
SELECT schedule, grp::int AS inst_id, min(period) AS period, min(t0) AS t0, max(t1) AS t1, min(mon) AS mon,
  (round(extract(epoch FROM min(t0) - TIMESTAMPTZ '2026-10-16 00:00+08') / 900.0))::int AS r0,
  (round(extract(epoch FROM max(t1) - TIMESTAMPTZ '2026-10-16 00:00+08') / 900.0))::int AS r1
FROM i GROUP BY schedule, grp;
CREATE UNIQUE INDEX ON inst (schedule, inst_id);
ANALYZE inst;
SELECT 'schedules' AS id, schedule, count(*) instances, count(*) - 1 boundaries, min(t0), max(t1) FROM inst GROUP BY schedule ORDER BY schedule;
CREATE TEMP TABLE clean ON COMMIT DROP AS SELECT meter_id FROM m.mclass WHERE cls = 'clean';
CREATE TEMP TABLE rdc ON COMMIT DROP AS SELECT rd.* FROM m.rd JOIN clean USING (meter_id);
CREATE INDEX ON rdc (meter_id, ts);
CREATE INDEX ON rdc (meter_id, nom);
ANALYZE rdc;
-- truth per instance and boundary-reading presence
CREATE TEMP TABLE tru ON COMMIT DROP AS
SELECT i.schedule, c.meter_id, i.inst_id, i.period,
  (SELECT sum(k.e) FROM m.truth_kw15 k WHERE k.meter_id = c.meter_id AND k.s >= i.r0 AND k.s < i.r1) AS e,
  (EXISTS (SELECT 1 FROM rdc WHERE rdc.meter_id = c.meter_id AND rdc.r = i.r0) AND EXISTS (SELECT 1 FROM rdc WHERE rdc.meter_id = c.meter_id AND rdc.r = i.r1)) AS bnd_ok
FROM inst i CROSS JOIN clean c;
-- (a) actual ts, half-open [t0, t1), with bucket; (b) same without bucket (v0.2 behaviour); (c) nominal ts, closed [t0, t1], with bucket
CREATE TABLE t.tou_state AS
SELECT i.schedule, r.meter_id, i.inst_id, i.period,
  counter_agg(r.ts, r.kwh, 'reset', NULL, tstzrange(i.t0, i.t1)) AS cs_a, counter_agg(r.ts, r.kwh) AS cs_b
FROM inst i JOIN rdc r ON r.ts >= i.t0 AND r.ts < i.t1 GROUP BY 1, 2, 3, 4;
CREATE TEMP TABLE st_c ON COMMIT DROP AS
SELECT i.schedule, r.meter_id, i.inst_id, i.period, counter_agg(r.nom, r.kwh, 'reset', NULL, tstzrange(i.t0, i.t1)) AS cs_c
FROM inst i JOIN rdc r ON r.nom >= i.t0 AND r.nom <= i.t1 GROUP BY 1, 2, 3, 4;
ANALYZE t.tou_state;
SELECT 'instance states' AS id, (SELECT count(*) FROM t.tou_state) a_b_states, (SELECT count(*) FROM st_c) c_states, (SELECT count(*) FROM tru) meter_instances;
-- default: every (schedule, meter, period) group has non-adjacent instances -> ERROR
CREATE TEMP TABLE grp ON COMMIT DROP AS SELECT DISTINCT schedule, meter_id, period FROM t.tou_state;
SELECT 'T-C16 default rollup errors' AS id, schedule, count(*) groups,
  count(*) FILTER (WHERE t.err(format('SELECT yunbao.rollup(cs_a) FROM t.tou_state WHERE schedule = %L AND meter_id = %s AND period = %L', schedule, meter_id, period)) LIKE 'ERROR: yunbao: counter states are not adjacent%') errored
FROM grp GROUP BY schedule ORDER BY schedule;
CREATE TEMP TABLE ru ON COMMIT DROP AS
SELECT schedule, meter_id, period, rollup(cs_a, NULL, 'bridge') bridge, rollup(cs_b) old_v02, rollup(cs_a, NULL, 'skip') skip,
  sum(delta(cs_a)) sum_inst, count(*) n_inst
FROM t.tou_state GROUP BY 1, 2, 3;
CREATE TEMP TABLE rc ON COMMIT DROP AS SELECT schedule, meter_id, period, rollup(cs_c, NULL, 'skip') skip_c, count(*) n_inst FROM st_c GROUP BY 1, 2, 3;
CREATE TEMP TABLE trp ON COMMIT DROP AS
SELECT schedule, meter_id, period, sum(e) e, bool_and(bnd_ok) all_bnd_ok, count(*) n_inst FROM tru GROUP BY 1, 2, 3;
SELECT 'T-C16 bridge = v0.2 rollup' AS id, ru.schedule, count(*) groups, max(abs(delta(bridge) - delta(old_v02))) max_abs_diff,
  count(*) FILTER (WHERE num_points(bridge) <> num_points(old_v02) OR drops(bridge) <> drops(old_v02)) n_or_drops_differ
FROM ru GROUP BY ru.schedule ORDER BY ru.schedule;
SELECT 'T-C16 skip = sum of instance deltas' AS id, ru.schedule, count(*) groups, max(abs(delta(skip) - sum_inst)) max_abs_diff,
  count(*) FILTER (WHERE skipped_gaps(skip) <> n_inst - 1 - (SELECT count(*) FROM (SELECT i.t0, lag(i.t1) OVER (ORDER BY i.t0) pt1 FROM t.tou_state s JOIN inst i USING (schedule, inst_id)
       WHERE s.schedule = ru.schedule AND s.meter_id = ru.meter_id AND s.period = ru.period) q WHERE q.t0 = q.pt1)) skipped_gaps_unexpected
FROM ru GROUP BY ru.schedule ORDER BY ru.schedule;
SELECT 'T-C16 totals vs truth (80 clean meters, whole window)' AS id, ru.schedule, ru.period, round(sum(tp.e)::numeric, 1) truth,
  round(sum(delta(bridge))::numeric, 1) bridge_v02, round((sum(delta(bridge)) / sum(tp.e))::numeric, 2) bridge_ratio,
  round(sum(delta(skip))::numeric, 1) skip_actual, round((sum(delta(skip)) / sum(tp.e))::numeric, 4) skip_ratio,
  round(sum(delta(rc.skip_c))::numeric, 1) skip_nominal_closed, round((sum(delta(rc.skip_c)) / sum(tp.e))::numeric, 4) skip_c_ratio
FROM ru JOIN trp tp USING (schedule, meter_id, period) JOIN rc USING (schedule, meter_id, period)
GROUP BY 2, 3 ORDER BY 2, 3;
SELECT 'T-C16 nominal closed skip vs truth by boundary completeness' AS id, rc.schedule, tp.all_bnd_ok, count(*) groups, sum(tp.n_inst) instances,
  max(abs(delta(rc.skip_c) - tp.e)) max_abs_err, max(abs(delta(rc.skip_c) - tp.e) / tp.n_inst) max_err_per_instance,
  count(*) FILTER (WHERE rc.n_inst <> tp.n_inst) groups_missing_instance_states
FROM rc JOIN trp tp USING (schedule, meter_id, period) GROUP BY 2, 3 ORDER BY 2, 3 DESC;
-- ===== T-C17 parallel (plan + fingerprints, no timing) =====
CREATE TEMP TABLE fp(mode text, h text) ON COMMIT DROP;
SET LOCAL max_parallel_workers_per_gather = 4;
SET LOCAL parallel_setup_cost = 0;
SET LOCAL parallel_tuple_cost = 0;
SET LOCAL min_parallel_table_scan_size = 0;
SET LOCAL enable_hashagg = off;
EXPLAIN (COSTS OFF) SELECT schedule, meter_id, period, rollup(cs_a, NULL, 'skip') FROM t.tou_state GROUP BY 1, 2, 3;
INSERT INTO fp SELECT 'parallel', md5(string_agg(c, '|' ORDER BY schedule, meter_id, period)) FROM (SELECT schedule, meter_id, period, rollup(cs_a, NULL, 'skip')::text c FROM t.tou_state GROUP BY 1, 2, 3) s;
SET LOCAL max_parallel_workers_per_gather = 0;
INSERT INTO fp SELECT 'serial', md5(string_agg(c, '|' ORDER BY schedule, meter_id, period)) FROM (SELECT schedule, meter_id, period, rollup(cs_a, NULL, 'skip')::text c FROM t.tou_state GROUP BY 1, 2, 3) s;
SELECT 'T-C17 parallel vs serial (rollup skip)' AS id, a.h parallel_md5, b.h serial_md5, a.h = b.h AS same FROM fp a, fp b WHERE a.mode = 'parallel' AND b.mode = 'serial';
DROP TABLE t.tou_state;
COMMIT;
