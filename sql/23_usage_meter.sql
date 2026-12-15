BEGIN;
SET LOCAL statement_timeout = '900s';
SET LOCAL temp_file_limit = '4GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 23_usage_meter.sql : T-B04 sum = whole delta (100 meters, 3 modes), T-B05 TOU schedule A vs plain SQL and vs truth (80 clean),
-- T-B06 empty instances do not vanish, T-B07 15-minute demand vs truth
CREATE TEMP TABLE r ON COMMIT DROP AS
SELECT r.meter_id, r.ts, r.kwh, r.nom, r.r, coalesce(e.ep, 0)::bigint AS ep
FROM m.rd r LEFT JOIN LATERAL (SELECT count(*) ep FROM m.inject_log l WHERE l.meter_id = r.meter_id AND l.kind = 'replacement' AND l.t0 <= r.ts) e ON true;
ANALYZE r;
-- ===== T-B04: full 15-minute grid covering all readings; sum of buckets vs delta(counter_agg) =====
CREATE TEMP TABLE b4 ON COMMIT DROP AS
SELECT x.meter_id, x.mode, sum(b.usage) AS sum_usage, count(*) AS buckets, count(*) FILTER (WHERE b.usage IS NULL) AS null_buckets,
  count(*) FILTER (WHERE b.readings = 0) AS empty_buckets, x.d AS delta
FROM (SELECT meter_id, 'reset' mode, counter_series_agg(ts, kwh) s, delta(counter_agg(ts, kwh)) d FROM r GROUP BY 1
      UNION ALL SELECT meter_id, 'ignore', counter_series_agg(ts, kwh, 'ignore'), delta(counter_agg(ts, kwh, 'ignore')) FROM r GROUP BY 1
      UNION ALL SELECT meter_id, 'epoch', counter_series_agg(ts, kwh, 'reset', ep), delta(counter_agg(ts, kwh, 'reset', ep)) FROM r GROUP BY 1) x
CROSS JOIN LATERAL bucket_usage(x.s, '2026-10-16 00:00+08', '2026-12-15 00:15+08', '15 minutes') b
GROUP BY x.meter_id, x.mode, x.d;
SELECT 'T-B04' AS id, mode, count(*) meters, max(abs(sum_usage - delta)) max_abs_diff, max(abs(sum_usage - delta) / nullif(delta, 0)) max_rel_diff,
  sum(buckets) buckets, sum(null_buckets) null_buckets, sum(empty_buckets) empty_buckets_with_value, round(sum(delta)::numeric, 3) total_delta
FROM b4 GROUP BY mode ORDER BY mode;
-- ===== TOU schedule A instances (same construction as toolkit project sql/50 section 2, schedule A only) =====
CREATE TEMP TABLE sched_rule (daytype text, period text, m_from int, m_to int) ON COMMIT DROP;
INSERT INTO sched_rule VALUES ('wd','off',0,360),('wd','half',360,660),('wd','off',660,840),('wd','half',840,1440),
 ('sat','off',0,360),('sat','half_sat',360,660),('sat','off',660,840),('sat','half_sat',840,1440),('sun','off',0,1440);
CREATE TEMP TABLE inst_raw ON COMMIT DROP AS
SELECT sr.period, (x.d + sr.m_from * interval '1 minute') AT TIME ZONE 'Asia/Taipei' AS t0, (x.d + sr.m_to * interval '1 minute') AT TIME ZONE 'Asia/Taipei' AS t1
FROM (SELECT d0::date AS d FROM generate_series(DATE '2026-10-16', DATE '2026-12-14', interval '1 day') g(d0)) x
JOIN sched_rule sr ON sr.daytype = CASE extract(isodow FROM x.d) WHEN 7 THEN 'sun' WHEN 6 THEN 'sat' ELSE 'wd' END;
CREATE TEMP TABLE inst ON COMMIT DROP AS
WITH o AS (SELECT *, to_char(t0,'YYYY-MM') AS mon,
             CASE WHEN lag(period) OVER w = period AND lag(t1) OVER w = t0 AND to_char(lag(t0) OVER w,'YYYY-MM') = to_char(t0,'YYYY-MM') THEN 0 ELSE 1 END AS nw
           FROM inst_raw WINDOW w AS (ORDER BY t0)),
 i AS (SELECT *, sum(nw) OVER (ORDER BY t0) AS grp FROM o)
SELECT grp::int AS inst_id, min(period) AS period, min(t0) AS t0, max(t1) AS t1, min(mon) AS mon,
  (round(extract(epoch FROM min(t0) - TIMESTAMPTZ '2026-10-16 00:00+08') / 900.0))::int AS r0,
  (round(extract(epoch FROM max(t1) - TIMESTAMPTZ '2026-10-16 00:00+08') / 900.0))::int AS r1
FROM i GROUP BY grp;
SELECT 'schedule A' AS id, count(*) instances, count(*) - 1 boundaries, min(t0), max(t1), (SELECT array_agg(DISTINCT inst_id = rn) FROM (SELECT inst_id, row_number() OVER (ORDER BY t0) rn FROM inst) z) ids_sequential FROM inst;
CREATE TEMP TABLE clean ON COMMIT DROP AS SELECT meter_id FROM m.mclass WHERE cls = 'clean';
CREATE TEMP TABLE rngs ON COMMIT DROP AS SELECT array_agg(tstzrange(t0, t1) ORDER BY inst_id) AS a FROM inst;
-- yunbao: actual timestamps and nominal (snapped) timestamps
CREATE TEMP TABLE yb_act ON COMMIT DROP AS
SELECT x.meter_id, b.idx AS inst_id, b.usage, b.readings, b.status
FROM (SELECT meter_id, counter_series_agg(ts, kwh) s FROM r WHERE meter_id IN (SELECT meter_id FROM clean) GROUP BY 1) x
CROSS JOIN LATERAL bucket_usage(x.s, (SELECT a FROM rngs), '20 minutes') b;
CREATE TEMP TABLE yb_nom ON COMMIT DROP AS
SELECT x.meter_id, b.idx AS inst_id, b.usage, b.readings, b.status
FROM (SELECT meter_id, counter_series_agg(nom, kwh) s FROM r WHERE meter_id IN (SELECT meter_id FROM clean) GROUP BY 1) x
CROSS JOIN LATERAL bucket_usage(x.s, (SELECT a FROM rngs), '15 minutes') b;
-- plain SQL "d": counter value at each instance boundary by linear interpolation on actual timestamps (clamped at the ends)
CREATE TEMP TABLE bnd ON COMMIT DROP AS SELECT DISTINCT t FROM (SELECT t0 AS t FROM inst UNION SELECT t1 FROM inst) z;
CREATE TEMP TABLE uact ON COMMIT DROP AS
SELECT c.meter_id, b.t,
  CASE WHEN p.ts IS NULL THEN f.kwh WHEN p.ts = b.t OR n.ts IS NULL THEN p.kwh
       ELSE p.kwh + (n.kwh - p.kwh) * extract(epoch FROM b.t - p.ts)::float8 / extract(epoch FROM n.ts - p.ts)::float8 END AS u
FROM clean c CROSS JOIN bnd b
LEFT JOIN LATERAL (SELECT ts, kwh FROM m.rd WHERE meter_id = c.meter_id AND ts <= b.t ORDER BY ts DESC LIMIT 1) p ON true
LEFT JOIN LATERAL (SELECT ts, kwh FROM m.rd WHERE meter_id = c.meter_id AND ts > b.t ORDER BY ts LIMIT 1) n ON true
LEFT JOIN LATERAL (SELECT kwh FROM m.rd WHERE meter_id = c.meter_id ORDER BY ts LIMIT 1) f ON true;
CREATE TEMP TABLE plain_d ON COMMIT DROP AS
SELECT c.meter_id, i.inst_id, u1.u - u0.u AS usage FROM clean c CROSS JOIN inst i
JOIN uact u0 ON u0.meter_id = c.meter_id AND u0.t = i.t0 JOIN uact u1 ON u1.meter_id = c.meter_id AND u1.t = i.t1;
-- truth per instance and boundary-reading presence (nominal readings at r0 and r1)
CREATE TEMP TABLE tru ON COMMIT DROP AS
SELECT c.meter_id, i.inst_id, i.period, i.mon, (SELECT sum(k.e) FROM m.truth_kw15 k WHERE k.meter_id = c.meter_id AND k.s >= i.r0 AND k.s < i.r1) AS e,
  EXISTS (SELECT 1 FROM m.rd WHERE meter_id = c.meter_id AND r = i.r0) AND EXISTS (SELECT 1 FROM m.rd WHERE meter_id = c.meter_id AND r = i.r1) AS bnd_ok
FROM clean c CROSS JOIN inst i;
SELECT 'T-B05 actual ts vs plain SQL d' AS id, count(*) rows_, count(p.usage) plain_rows, count(*) FILTER (WHERE y.usage IS NULL) yb_null,
  max(abs(y.usage - p.usage)) max_abs_diff FROM yb_act y FULL JOIN plain_d p USING (meter_id, inst_id);
SELECT 'T-B05 nominal vs truth' AS id, t.bnd_ok, count(*) rows_, max(abs(y.usage - t.e)) max_abs_err, round(avg(abs(y.usage - t.e))::numeric, 6) avg_abs_err,
  round(sum(y.usage)::numeric, 3) yb_total, round(sum(t.e)::numeric, 3) truth_total, round((100 * sum(abs(y.usage - t.e)) / sum(t.e))::numeric, 4) gross_err_pct
FROM yb_nom y JOIN tru t USING (meter_id, inst_id) GROUP BY t.bnd_ok ORDER BY 2 DESC;
SELECT 'T-B05 actual ts vs truth' AS id, t.bnd_ok, count(*) rows_, max(abs(y.usage - t.e)) max_abs_err, round(avg(abs(y.usage - t.e))::numeric, 6) avg_abs_err
FROM yb_act y JOIN tru t USING (meter_id, inst_id) GROUP BY t.bnd_ok ORDER BY 2 DESC;
SELECT 'T-B05 per meter: sum of instances' AS id, count(*) meters,
  max(abs(s.sum_nom - d.delta_nom)) max_diff_vs_delta_nom, max(abs(s.sum_nom - tw.e)) max_diff_vs_truth_window,
  round(sum(s.sum_nom)::numeric, 3) sum_nom, round(sum(tw.e)::numeric, 3) truth_window
FROM (SELECT meter_id, sum(usage) sum_nom FROM yb_nom GROUP BY 1) s
JOIN (SELECT meter_id, delta(counter_agg(nom, kwh)) delta_nom FROM r GROUP BY 1) d USING (meter_id)
JOIN (SELECT meter_id, sum(e) e FROM m.truth_kw15 GROUP BY 1) tw USING (meter_id);
SELECT 'T-B05 monthly by period (nominal)' AS id, t.mon, t.period, round(sum(y.usage)::numeric, 3) yb, round(sum(t.e)::numeric, 3) truth, round((sum(y.usage) - sum(t.e))::numeric, 3) diff
FROM yb_nom y JOIN tru t USING (meter_id, inst_id) GROUP BY 2, 3 ORDER BY 2, 3;
-- ===== T-B06: empty instances (no reading inside) keep a row and a value =====
SELECT 'T-B06' AS id, count(*) rows_, (SELECT count(*) FROM inst) * (SELECT count(*) FROM clean) expected_rows,
  count(*) FILTER (WHERE y.usage IS NULL) null_usage, count(*) FILTER (WHERE y.readings = 0) instances_without_readings,
  round(sum(y.usage) FILTER (WHERE y.readings = 0)::numeric, 3) usage_in_empty, round(sum(t.e) FILTER (WHERE y.readings = 0)::numeric, 3) truth_in_empty,
  count(*) FILTER (WHERE y.status = 'gap') status_gap, count(*) FILTER (WHERE y.status = 'partial') status_partial
FROM yb_nom y JOIN tru t USING (meter_id, inst_id);
-- ===== T-B07: 15-minute demand =====
CREATE TEMP TABLE dem ON COMMIT DROP AS
SELECT x.meter_id, d.bucket_start, d.demand, d.status
FROM (SELECT meter_id, counter_series_agg(nom, kwh) s FROM r WHERE meter_id IN (SELECT meter_id FROM clean) GROUP BY 1) x
CROSS JOIN LATERAL bucket_demand(x.s, '2026-10-16 00:00+08', '2026-12-15 00:00+08', '15 minutes', '15 minutes') d;
CREATE TEMP TABLE demt ON COMMIT DROP AS
SELECT d.*, k.kw AS truth_kw, k.s, (EXISTS (SELECT 1 FROM m.rd WHERE meter_id = d.meter_id AND r = k.s) AND EXISTS (SELECT 1 FROM m.rd WHERE meter_id = d.meter_id AND r = k.s + 1)) AS both_readings
FROM dem d JOIN m.truth_kw15 k ON k.meter_id = d.meter_id AND k.t0 = d.bucket_start;
SELECT 'T-B07 demand (nominal) vs truth' AS id, both_readings, count(*) blocks, count(*) FILTER (WHERE demand IS NULL) null_blocks,
  max(abs(demand - truth_kw)) max_abs_err_kw, round(avg(abs(demand - truth_kw))::numeric, 6) avg_abs_err_kw
FROM demt GROUP BY 2 ORDER BY 2 DESC;
SELECT 'T-B07 monthly max demand vs truth_month_demand' AS id, count(*) meter_months, count(*) FILTER (WHERE abs(y.mx - t.max_kw) <= 0.005) within_0_005_kw,
  max(abs(y.mx - t.max_kw)) max_abs_diff_kw
FROM (SELECT meter_id, date_trunc('month', bucket_start) mon, max(demand) mx FROM dem GROUP BY 1, 2) y
JOIN (SELECT meter_id, date_trunc('month', t0) mon, max(kw) max_kw FROM m.truth_kw15 GROUP BY 1, 2) t USING (meter_id, mon);
-- actual-timestamp demand for meter 1 vs plain SQL interpolation at every block boundary
CREATE TEMP TABLE g1 ON COMMIT DROP AS SELECT generate_series('2026-10-16 00:00+08'::timestamptz, '2026-12-15 00:00+08', '15 minutes') AS t;
CREATE TEMP TABLE u1 ON COMMIT DROP AS
SELECT g.t, CASE WHEN p.ts IS NULL THEN f.kwh WHEN p.ts = g.t OR n.ts IS NULL THEN p.kwh
       ELSE p.kwh + (n.kwh - p.kwh) * extract(epoch FROM g.t - p.ts)::float8 / extract(epoch FROM n.ts - p.ts)::float8 END AS u
FROM g1 g
LEFT JOIN LATERAL (SELECT ts, kwh FROM m.rd WHERE meter_id = 1 AND ts <= g.t ORDER BY ts DESC LIMIT 1) p ON true
LEFT JOIN LATERAL (SELECT ts, kwh FROM m.rd WHERE meter_id = 1 AND ts > g.t ORDER BY ts LIMIT 1) n ON true
LEFT JOIN LATERAL (SELECT kwh FROM m.rd WHERE meter_id = 1 ORDER BY ts LIMIT 1) f ON true;
SELECT 'T-B07 meter 1 actual-ts demand vs plain SQL' AS id, count(*) blocks, max(abs(d.demand - (b.u - a.u) * 4)) max_abs_diff_kw
FROM bucket_demand((SELECT counter_series_agg(ts, kwh) FROM m.rd WHERE meter_id = 1), '2026-10-16 00:00+08', '2026-12-15 00:00+08') d
JOIN u1 a ON a.t = d.bucket_start JOIN u1 b ON b.t = d.bucket_end;
COMMIT;
