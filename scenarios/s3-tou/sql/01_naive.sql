BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 01_naive.sql : S3 naive TOU billing on 80 clean meters vs generator truth
--  N1: lag difference of cumulative readings, attributed to the TOU period of the later reading's raw timestamp
--  N2: per-instance counter_agg states rolled up per meter/month/period: default, bridge, skip (actual ts, [t0, t1))
\i sql/00_schedule.sql
SELECT 'S3-01 schedule TW3' AS id, count(*) instances, min(t0), max(t1) FROM inst;
SELECT 'S3-01 instances by period' AS id, period, count(*) instances, sum(slots) slots FROM inst GROUP BY period ORDER BY period;
CREATE TEMP TABLE clean ON COMMIT DROP AS SELECT meter_id FROM m.mclass WHERE cls = 'clean';
CREATE TEMP TABLE r ON COMMIT DROP AS SELECT rd.meter_id, rd.ts, rd.nom, rd.r, rd.kwh FROM m.rd JOIN clean USING (meter_id);
CREATE INDEX ON r (meter_id, r);
ANALYZE r;
-- truth per instance
CREATE TEMP TABLE tru ON COMMIT DROP AS
SELECT c.meter_id, i.inst_id, i.period, i.mon, i.t0, i.t1,
  (SELECT sum(k.e) FROM m.truth_kw15 k WHERE k.meter_id = c.meter_id AND k.s >= i.r0 AND k.s < i.r1) AS e,
  (a.meter_id IS NOT NULL AND b.meter_id IS NOT NULL) AS bnd_ok
FROM inst i CROSS JOIN clean c
LEFT JOIN r a ON a.meter_id = c.meter_id AND a.r = i.r0
LEFT JOIN r b ON b.meter_id = c.meter_id AND b.r = i.r1;
SELECT 'S3-01 truth instances' AS id, bnd_ok, count(*) meter_instances, count(*) FILTER (WHERE e IS NULL) truth_null FROM tru GROUP BY bnd_ok ORDER BY bnd_ok DESC;
-- N1
CREATE TEMP TABLE lg ON COMMIT DROP AS
SELECT meter_id, ts, kwh - lag(kwh) OVER w AS d FROM r WINDOW w AS (PARTITION BY meter_id ORDER BY ts);
CREATE TEMP TABLE n1 ON COMMIT DROP AS
SELECT l.meter_id, si.inst_id, sum(l.d) u
FROM lg l JOIN slot_inst si ON si.s = (SELECT sp.s FROM slot_p sp WHERE l.ts >= sp.t AND l.ts < sp.t + interval '15 minutes')
WHERE l.d IS NOT NULL GROUP BY 1, 2;
SELECT 'S3-01 N1 lag by period of raw ts, per instance vs truth' AS id, t.bnd_ok, count(*) meter_instances,
  count(n.u) naive_rows, max(abs(coalesce(n.u, 0) - t.e)) max_abs_err, round(avg(abs(coalesce(n.u, 0) - t.e))::numeric, 6) avg_abs_err,
  round((100 * sum(abs(coalesce(n.u, 0) - t.e)) / sum(t.e))::numeric, 4) gross_err_pct
FROM tru t LEFT JOIN n1 n USING (meter_id, inst_id) GROUP BY t.bnd_ok ORDER BY t.bnd_ok DESC;
SELECT 'S3-01 N1 totals by period' AS id, t.period, round(sum(coalesce(n.u, 0))::numeric, 3) naive_total, round(sum(t.e)::numeric, 3) truth_total,
  round((sum(coalesce(n.u, 0)) / sum(t.e))::numeric, 4) ratio
FROM tru t LEFT JOIN n1 n USING (meter_id, inst_id) GROUP BY t.period ORDER BY t.period;
-- N2: per-instance states
CREATE TEMP TABLE st ON COMMIT DROP AS
SELECT i.inst_id, i.period, i.mon, r.meter_id, counter_agg(r.ts, r.kwh, 'reset', NULL, tstzrange(i.t0, i.t1)) cs
FROM inst i JOIN r ON r.ts >= i.t0 AND r.ts < i.t1 GROUP BY i.inst_id, i.period, i.mon, r.meter_id;
SELECT 'S3-01 N2 instance states' AS id, count(*) states, (SELECT count(*) FROM inst) * 80 AS possible, (SELECT count(*) FROM inst) * 80 - count(*) missing_states FROM st;
SELECT 'S3-01 N2 default rollup per meter/month/period' AS id, count(*) groups,
  count(*) FILTER (WHERE t.err(format('SELECT yunbao.rollup(cs) FROM st WHERE meter_id = %s AND mon = %L AND period = %L', meter_id, mon, period)) LIKE 'ERROR: yunbao: counter states are not adjacent%') errored_not_adjacent
FROM (SELECT DISTINCT meter_id, mon, period FROM st) g;
SELECT 'S3-01 N2 default rollup message (meter 1, 2026-11, peak)' AS id, t.err($q$SELECT yunbao.rollup(cs) FROM st WHERE meter_id = 1 AND mon = '2026-11' AND period = 'peak'$q$) msg;
CREATE TEMP TABLE n2 ON COMMIT DROP AS
SELECT meter_id, mon, period, delta(rollup(cs, NULL, 'bridge')) bridge, delta(rollup(cs, NULL, 'skip')) skip, sum(delta(cs)) sum_inst, count(*) n_inst, skipped_gaps(rollup(cs, NULL, 'skip')) sg
FROM st GROUP BY 1, 2, 3;
CREATE TEMP TABLE tp ON COMMIT DROP AS SELECT meter_id, mon, period, sum(e) e, bool_and(bnd_ok) all_bnd_ok FROM tru GROUP BY 1, 2, 3;
SELECT 'S3-01 N2 bridge / skip vs truth by period' AS id, p.period, count(*) groups,
  round(sum(p.e)::numeric, 3) truth, round(sum(n.bridge)::numeric, 3) bridge, round((sum(n.bridge) / sum(p.e))::numeric, 4) bridge_ratio,
  round(sum(n.skip)::numeric, 3) skip, round((sum(n.skip) / sum(p.e))::numeric, 4) skip_ratio
FROM tp p LEFT JOIN n2 n USING (meter_id, mon, period) GROUP BY p.period ORDER BY p.period;
SELECT 'S3-01 N2 per group error' AS id, count(*) groups, count(n.bridge) groups_with_state,
  max(abs(n.bridge - p.e)) bridge_max_abs_err, max(abs(n.skip - p.e)) skip_max_abs_err,
  max(abs(n.skip - p.e)) FILTER (WHERE p.all_bnd_ok) skip_max_abs_err_bnd_ok
FROM tp p LEFT JOIN n2 n USING (meter_id, mon, period);
SELECT 'S3-01 sample meter 1 by month/period' AS id, p.mon, p.period, round(n1s.u::numeric, 3) n1_lag, round(n.bridge::numeric, 3) bridge, round(n.skip::numeric, 3) skip, round(p.e::numeric, 3) truth
FROM tp p LEFT JOIN n2 n USING (meter_id, mon, period)
LEFT JOIN (SELECT t.meter_id, t.mon, t.period, sum(coalesce(n1.u, 0)) u FROM tru t LEFT JOIN n1 n1 USING (meter_id, inst_id) GROUP BY 1, 2, 3) n1s USING (meter_id, mon, period)
WHERE p.meter_id = 1 ORDER BY p.mon, p.period;
COMMIT;
