-- 34b_rollup_gap_tou_supp.sql : supplementary checks for T-C16 (same setup as sql/34)
-- (1) toolkit project's sql/50 section 7d rolled up per (schedule, meter, MONTH, period); reproduce that grouping with bridge
-- (2) schedule C: skip differs from the plain sum of instance deltas because some same-period instances are adjacent (month boundary); expected = sum of deltas + step across each adjacent pair
BEGIN;
SET LOCAL statement_timeout = '900s';
SET LOCAL temp_file_limit = '4GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
\x off
-- x bucket range hand cases, T-C16 TOU schedules A/B/C (80 clean meters), T-C17 parallel rollup with new args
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
CREATE TEMP TABLE tou_state ON COMMIT DROP AS
SELECT i.schedule, r.meter_id, i.inst_id, i.period, i.mon, i.t0, i.t1,
  counter_agg(r.ts, r.kwh, 'reset', NULL, tstzrange(i.t0, i.t1)) AS cs_a, counter_agg(r.ts, r.kwh) AS cs_b
FROM inst i JOIN rdc r ON r.ts >= i.t0 AND r.ts < i.t1 GROUP BY 1, 2, 3, 4, 5, 6, 7;

ANALYZE tou_state;
SELECT 'T-C16s A per month: bridge vs truth (toolkit sql/50 7d: half 1174218.5, half_sat 880423.0, off 1182940.8)' AS id, s.period,
  round(sum(s.bridge)::numeric, 1) bridge_per_month, round(sum(s.old_v02)::numeric, 1) v02_per_month, round(sum(s.skip)::numeric, 1) skip_per_month
FROM (SELECT meter_id, mon, period, delta(rollup(cs_a, NULL, 'bridge')) bridge, delta(rollup(cs_b)) old_v02, delta(rollup(cs_a, NULL, 'skip')) skip
      FROM tou_state WHERE schedule = 'A' GROUP BY 1, 2, 3) s GROUP BY 2 ORDER BY 2;
WITH p AS (SELECT schedule, meter_id, period, t0, t1, cs_a, lag(t1) OVER w AS pt1, lag(cs_a) OVER w AS pcs FROM tou_state WINDOW w AS (PARTITION BY schedule, meter_id, period ORDER BY t0)),
 adj AS (SELECT schedule, meter_id, period, count(*) FILTER (WHERE t0 = pt1) n_adj,
           coalesce(sum(CASE WHEN t0 = pt1 THEN CASE WHEN first_val(cs_a) >= last_val(pcs) THEN first_val(cs_a) - last_val(pcs) ELSE first_val(cs_a) END END), 0) step,
           sum(delta(cs_a)) sum_inst FROM p GROUP BY 1, 2, 3),
 r AS (SELECT schedule, meter_id, period, delta(rollup(cs_a, NULL, 'skip')) skip FROM tou_state GROUP BY 1, 2, 3)
SELECT 'T-C16s skip = sum of instance deltas + steps across adjacent same-period pairs' AS id, schedule, count(*) groups, sum(n_adj) adjacent_pairs,
  count(*) FILTER (WHERE n_adj > 0) groups_with_adjacent, max(abs(skip - sum_inst - step)) max_abs_diff
FROM adj JOIN r USING (schedule, meter_id, period) GROUP BY 2 ORDER BY 2;
SELECT 'adjacent same-period instance pairs (per meter)' AS id, a.schedule, a.period, a.t1 AS boundary FROM inst a JOIN inst b ON a.schedule = b.schedule AND a.period = b.period AND b.t0 = a.t1 ORDER BY 2, 4;
COMMIT;
