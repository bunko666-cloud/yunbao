BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 01_naive.sql : S1 naive SQL on raw timestamps (80 clean meters) vs generator truth
CREATE TEMP TABLE clean ON COMMIT DROP AS SELECT meter_id FROM m.mclass WHERE cls = 'clean';
CREATE TEMP TABLE r ON COMMIT DROP AS SELECT rd.meter_id, rd.ts, rd.nom, rd.r, rd.kwh FROM m.rd JOIN clean USING (meter_id);
ANALYZE r;
SELECT 'S1-01 data' AS id, count(*) readings, count(DISTINCT meter_id) meters, min(ts), max(ts),
  min(extract(epoch FROM ts - nom)) min_jitter_s, max(extract(epoch FROM ts - nom)) max_jitter_s,
  count(*) FILTER (WHERE ts < nom) early, count(*) FILTER (WHERE ts = nom) on_time, count(*) FILTER (WHERE ts > nom) late
FROM r;
-- truth per 15-min block s = [nom s, nom s+1); hourly / daily sums of truth
CREATE TEMP TABLE tru15 ON COMMIT DROP AS
SELECT k.meter_id, k.s, k.t0, k.e, (a.meter_id IS NOT NULL AND b.meter_id IS NOT NULL) AS bnd_ok
FROM m.truth_kw15 k JOIN clean USING (meter_id) LEFT JOIN r a ON a.meter_id = k.meter_id AND a.r = k.s LEFT JOIN r b ON b.meter_id = k.meter_id AND b.r = k.s + 1;
SELECT 'S1-01 truth blocks' AS id, bnd_ok, count(*) FROM tru15 GROUP BY 2 ORDER BY 2 DESC;
-- N1: group by time_bucket on raw ts, usage = max - min within the bucket (15 min / 1 hour / 1 day)
CREATE TEMP TABLE n1_15 ON COMMIT DROP AS SELECT meter_id, time_bucket('15 minutes', ts) b, max(kwh) - min(kwh) u, count(*) n FROM r GROUP BY 1, 2;
CREATE TEMP TABLE n1_h  ON COMMIT DROP AS SELECT meter_id, date_trunc('hour', ts) b, max(kwh) - min(kwh) u FROM r GROUP BY 1, 2;
CREATE TEMP TABLE n1_d  ON COMMIT DROP AS SELECT meter_id, date_trunc('day', ts) b, max(kwh) - min(kwh) u FROM r GROUP BY 1, 2;
SELECT 'S1-01 N1 15min group: readings per bucket' AS id, n, count(*) buckets FROM n1_15 GROUP BY n ORDER BY n;
-- N2: lag difference, attributed to the bucket of the later reading's raw ts
CREATE TEMP TABLE lg ON COMMIT DROP AS
SELECT meter_id, ts, lag(ts) OVER w pts, kwh - lag(kwh) OVER w d FROM r WINDOW w AS (PARTITION BY meter_id ORDER BY ts);
CREATE TEMP TABLE n2_15 ON COMMIT DROP AS SELECT meter_id, time_bucket('15 minutes', ts) b, sum(d) u FROM lg WHERE d IS NOT NULL GROUP BY 1, 2;
CREATE TEMP TABLE n2_h  ON COMMIT DROP AS SELECT meter_id, date_trunc('hour', ts) b, sum(d) u FROM lg WHERE d IS NOT NULL GROUP BY 1, 2;
CREATE TEMP TABLE n2_d  ON COMMIT DROP AS SELECT meter_id, date_trunc('day', ts) b, sum(d) u FROM lg WHERE d IS NOT NULL GROUP BY 1, 2;
-- truth at each granularity (complete buckets only: 15-min from 2026-10-16 00:00 to 2026-12-15 00:00)
CREATE TEMP TABLE t15 ON COMMIT DROP AS SELECT meter_id, t0 b, e, bnd_ok FROM tru15;
CREATE TEMP TABLE th  ON COMMIT DROP AS SELECT meter_id, date_trunc('hour', t0) b, sum(e) e, bool_and(bnd_ok) bnd_ok FROM tru15 GROUP BY 1, 2;
CREATE TEMP TABLE td  ON COMMIT DROP AS SELECT meter_id, date_trunc('day', t0) b, sum(e) e, bool_and(bnd_ok) bnd_ok FROM tru15 GROUP BY 1, 2;
SELECT 'S1-01 N1 15min max-min vs truth' AS id, count(*) buckets, count(n.u) naive_rows, round(sum(n.u)::numeric, 3) naive_total, round(sum(t.e)::numeric, 3) truth_total,
  max(abs(coalesce(n.u, 0) - t.e)) max_abs_err, round(avg(abs(coalesce(n.u, 0) - t.e))::numeric, 6) avg_abs_err FROM t15 t LEFT JOIN n1_15 n USING (meter_id, b);
SELECT 'S1-01 N1 hourly max-min vs truth' AS id, count(*) buckets, round(sum(n.u)::numeric, 3) naive_total, round(sum(t.e)::numeric, 3) truth_total,
  round((sum(n.u) / sum(t.e))::numeric, 4) ratio, max(abs(n.u - t.e)) max_abs_err, round(avg(abs(n.u - t.e))::numeric, 6) avg_abs_err,
  round(avg(n.u / nullif(t.e, 0))::numeric, 4) avg_ratio FROM th t LEFT JOIN n1_h n USING (meter_id, b);
SELECT 'S1-01 N1 daily max-min vs truth' AS id, count(*) buckets, min(t.b)::date first_day, max(t.b)::date last_day, round(sum(n.u)::numeric, 3) naive_total, round(sum(t.e)::numeric, 3) truth_total,
  round((sum(n.u) / sum(t.e))::numeric, 5) ratio, max(abs(n.u - t.e)) max_abs_err, round(avg(abs(n.u - t.e))::numeric, 6) avg_abs_err FROM td t LEFT JOIN n1_d n USING (meter_id, b);
SELECT 'S1-01 N2 15min lag vs truth' AS id, count(*) buckets, count(n.u) naive_rows, round(sum(coalesce(n.u, 0))::numeric, 3) naive_total, round(sum(t.e)::numeric, 3) truth_total,
  max(abs(coalesce(n.u, 0) - t.e)) max_abs_err, round(avg(abs(coalesce(n.u, 0) - t.e))::numeric, 6) avg_abs_err,
  max(abs(coalesce(n.u, 0) - t.e)) FILTER (WHERE t.bnd_ok) max_abs_err_bnd_ok FROM t15 t LEFT JOIN n2_15 n USING (meter_id, b);
SELECT 'S1-01 N2 hourly lag vs truth' AS id, count(*) buckets, round(sum(coalesce(n.u, 0))::numeric, 3) naive_total, round(sum(t.e)::numeric, 3) truth_total,
  max(abs(coalesce(n.u, 0) - t.e)) max_abs_err, round(avg(abs(coalesce(n.u, 0) - t.e))::numeric, 6) avg_abs_err,
  max(abs(coalesce(n.u, 0) - t.e)) FILTER (WHERE t.bnd_ok) max_abs_err_bnd_ok, round(avg(abs(coalesce(n.u, 0) - t.e)) FILTER (WHERE t.bnd_ok)::numeric, 6) avg_abs_err_bnd_ok FROM th t LEFT JOIN n2_h n USING (meter_id, b);
SELECT 'S1-01 N2 daily lag vs truth' AS id, count(*) buckets, round(sum(coalesce(n.u, 0))::numeric, 3) naive_total, round(sum(t.e)::numeric, 3) truth_total,
  max(abs(coalesce(n.u, 0) - t.e)) max_abs_err, round(avg(abs(coalesce(n.u, 0) - t.e))::numeric, 6) avg_abs_err FROM td t LEFT JOIN n2_d n USING (meter_id, b);
-- meter 1 sample: first hours
SELECT 'S1-01 sample meter 1 hourly' AS id, t.b, round(n1.u::numeric, 3) n1_maxmin, round(n2.u::numeric, 3) n2_lag, round(t.e::numeric, 3) truth
FROM th t LEFT JOIN n1_h n1 USING (meter_id, b) LEFT JOIN n2_h n2 USING (meter_id, b) WHERE t.meter_id = 1 ORDER BY t.b LIMIT 6;
SELECT 'S1-01 sample meter 1 15min' AS id, t.b, n1.n readings_in_bucket, round(n1.u::numeric, 3) n1_maxmin, round(n2.u::numeric, 3) n2_lag, round(t.e::numeric, 3) truth
FROM t15 t LEFT JOIN n1_15 n1 USING (meter_id, b) LEFT JOIN n2_15 n2 USING (meter_id, b) WHERE t.meter_id = 1 ORDER BY t.b LIMIT 6;
COMMIT;
