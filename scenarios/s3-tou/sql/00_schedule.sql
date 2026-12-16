-- 00_schedule.sql : included by the S3 scripts (no BEGIN/COMMIT here; runs inside the caller's transaction)
-- Example Taiwan-like three-period TOU schedule "TW3" (示範用，不是台電公告費率):
--   weekday  : off 00-09, half 09-16, peak 16-22, half 22-24
--   Saturday : off 00-09, half_sat 09-24
--   Sunday   : off 00-24
-- Instances are built from 15-minute slots produced by yunbao.time_bucket_range; consecutive slots with the same
-- period and the same month are merged (instances do not cross month boundaries), same construction as sql/34 schedule B.
CREATE TEMP TABLE sched_rule (daytype text, period text, m_from int, m_to int) ON COMMIT DROP;
INSERT INTO sched_rule VALUES ('wd','off',0,540),('wd','half',540,960),('wd','peak',960,1320),('wd','half',1320,1440),
 ('sat','off',0,540),('sat','half_sat',540,1440),('sun','off',0,1440);
CREATE TEMP TABLE slot ON COMMIT DROP AS
SELECT g AS t, time_bucket_range('15 minutes', g) AS rng,
  (round(extract(epoch FROM g - timestamptz '2026-10-16 00:00+08') / 900.0))::int AS s
FROM generate_series(timestamptz '2026-10-16 00:00+08', timestamptz '2026-12-14 23:45+08', interval '15 minutes') g;
CREATE TEMP TABLE slot_p ON COMMIT DROP AS
SELECT s.t, s.rng, s.s, sr.period,
  CASE extract(isodow FROM s.t) WHEN 7 THEN 'sun' WHEN 6 THEN 'sat' ELSE 'wd' END AS daytype,
  to_char(s.t, 'YYYY-MM') AS mon,
  (extract(hour FROM s.t) * 60 + extract(minute FROM s.t))::int AS m
FROM slot s JOIN sched_rule sr
  ON sr.daytype = CASE extract(isodow FROM s.t) WHEN 7 THEN 'sun' WHEN 6 THEN 'sat' ELSE 'wd' END
 AND (extract(hour FROM s.t) * 60 + extract(minute FROM s.t)) >= sr.m_from
 AND (extract(hour FROM s.t) * 60 + extract(minute FROM s.t)) < sr.m_to;
CREATE TEMP TABLE inst_raw ON COMMIT DROP AS
SELECT *, CASE WHEN lag(period) OVER w = period AND lag(mon) OVER w = mon THEN 0 ELSE 1 END AS nw
FROM slot_p WINDOW w AS (ORDER BY t);
CREATE TEMP TABLE inst0 ON COMMIT DROP AS SELECT *, sum(nw) OVER (ORDER BY t) AS grp FROM inst_raw;
CREATE TEMP TABLE inst ON COMMIT DROP AS
SELECT grp::int AS inst_id, min(period) AS period, min(daytype) AS daytype, min(mon) AS mon,
  min(lower(rng)) AS t0, max(upper(rng)) AS t1, min(s) AS r0, max(s) + 1 AS r1, count(*) AS slots
FROM inst0 GROUP BY grp;
CREATE UNIQUE INDEX ON inst (inst_id);
CREATE TEMP TABLE slot_inst ON COMMIT DROP AS SELECT s, grp::int AS inst_id, period, mon FROM inst0;
CREATE UNIQUE INDEX ON slot_inst (s);
ANALYZE inst;
