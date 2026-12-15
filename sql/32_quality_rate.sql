BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
\x off
-- 32_quality_rate.sql : T-Q03 spike_mode hand cases (irregular intervals), T-Q04 meters: delta = v0.2, rate vs plain SQL, parallel
-- hand series = energy per reading (kWh in the interval): normally 1 kWh per 15 min; after a 2-hour outage the first reading carries 8 kWh (2 h x 4 kW, legitimate)
CREATE TEMP TABLE q1(t timestamptz, v float8) ON COMMIT DROP;
INSERT INTO q1 VALUES ('2026-01-01 00:00',1),('2026-01-01 00:15',1),('2026-01-01 00:30',1),('2026-01-01 02:30',8),('2026-01-01 02:45',1),('2026-01-01 03:00',1);
-- same cadence but a real one-point spike (glitch 9 kWh at 15-minute spacing) and a real dip
CREATE TEMP TABLE q2(t timestamptz, v float8) ON COMMIT DROP;
INSERT INTO q2 VALUES ('2026-01-01 00:00',5),('2026-01-01 00:15',5),('2026-01-01 00:30',13),('2026-01-01 00:45',5),('2026-01-01 01:00',6),('2026-01-01 01:15',0),('2026-01-01 01:30',6);
-- thresholds: delta 5 kWh per step; rate 20 kWh/h (= 5 kWh per 15 minutes)
SELECT 'T-Q03 outage + legit delta' AS id, m.mode, j->>'spike_mode' AS spike_mode, (j->>'spikes')::int spikes, (j->>'dips')::int dips,
  (j->>'negative_deltas_unexplained')::int unexplained, m.exp_spikes, (j->>'spikes')::int = m.exp_spikes AS ok
FROM (VALUES ('delta (4 args)', 1), ('delta', 1), ('rate', 0)) m(mode, exp_spikes)
CROSS JOIN LATERAL (SELECT CASE m.mode WHEN 'delta (4 args)' THEN quality_agg(t, v, '20 minutes', 5)
                                       WHEN 'delta' THEN quality_agg(t, v, '20 minutes', 5, 'delta')
                                       ELSE quality_agg(t, v, '20 minutes', 20, 'rate') END j FROM q1) z;
SELECT 'T-Q03 rate arithmetic at 02:30' AS id, (8 - 1) / 2.0 AS left_rate_per_h, (8 - 1) / 0.25 AS right_rate_per_h, 'left 3.5 <= 20 so not a spike in rate mode' AS note;
SELECT 'T-Q03 real spike and dip' AS id, m.mode, (j->>'spikes')::int spikes, (j->>'dips')::int dips, (j->>'negative_deltas')::int neg, (j->>'negative_deltas_unexplained')::int unexplained,
  ((j->>'spikes')::int, (j->>'dips')::int, (j->>'negative_deltas_unexplained')::int) = (1, 1, 0) AS ok
FROM (VALUES ('delta'), ('rate')) m(mode)
CROSS JOIN LATERAL (SELECT CASE m.mode WHEN 'delta' THEN quality_agg(t, v, '20 minutes', 5, 'delta') ELSE quality_agg(t, v, '20 minutes', 20, 'rate') END j FROM q2) z;
SELECT 'T-Q03 NULL mode = delta' AS id, quality_agg(t, v, '20 minutes', 5, NULL) = quality_agg(t, v, '20 minutes', 5) AS same FROM q1;
SELECT 'T-Q03 errors' AS id, v.id2, t.err(v.q) result FROM (VALUES
 ('unknown mode', $q$SELECT yunbao.quality_agg(t, 1, '20 minutes', 5, 'ratio') FROM (VALUES (now())) x(t)$q$),
 ('mode differs in group', $q$SELECT yunbao.quality_agg(t, 1, '20 minutes', 5, m) FROM (VALUES (now(), 'delta'), (now() + interval '1 minute', 'rate')) x(t, m)$q$)) v(id2, q);
-- ===== T-Q04 meters =====
CREATE TEMP TABLE yq ON COMMIT DROP AS
SELECT meter_id, quality_agg(ts, kwh, '20 min', 50) j4, quality_agg(ts, kwh, '20 min', 50, 'delta') jd, quality_agg(ts, kwh, '20 min', 200, 'rate') jr
FROM m.reading_15m GROUP BY meter_id;
SELECT 'T-Q04 delta mode = 4-arg = v0.2 totals' AS id, count(*) meters, count(*) FILTER (WHERE (j4 - 'spike_mode') <> (jd - 'spike_mode')) differ_4arg_vs_delta,
  sum((jd->>'gaps')::int) gaps, sum((jd->>'spikes')::int) spikes, sum((jd->>'dips')::int) dips, sum((jd->>'negative_deltas')::int) neg,
  sum((jd->>'negative_deltas_unexplained')::int) unexplained, '(v0.2: 2836 / 4 / 6 / 20 / 10)' AS v02
FROM yq;
CREATE TEMP TABLE pr ON COMMIT DROP AS
WITH s AS (SELECT meter_id, ts, kwh, lag(ts) OVER w pts, lag(kwh) OVER w a, lag(kwh, 2) OVER w a2, lag(ts, 2) OVER w pts2, lead(kwh) OVER w c, lead(ts) OVER w nts
           FROM m.reading_15m WINDOW w AS (PARTITION BY meter_id ORDER BY ts)),
h AS (SELECT *, extract(epoch FROM ts - pts) / 3600.0 h1, extract(epoch FROM nts - ts) / 3600.0 h2, extract(epoch FROM pts - pts2) / 3600.0 h0 FROM s),
f AS (SELECT *, ((kwh - a) / h1 > 200 AND (kwh - c) / h2 > 200) AS spike, ((a - kwh) / h1 > 200 AND (c - kwh) / h2 > 200) AS dip,
             ((a - a2) / h0 > 200 AND (a - kwh) / h1 > 200) AS prev_spike FROM h)
SELECT meter_id, count(*) FILTER (WHERE spike) spikes, count(*) FILTER (WHERE dip) dips, count(*) FILTER (WHERE kwh < a) neg,
  count(*) FILTER (WHERE kwh < a AND NOT coalesce(dip, false) AND NOT coalesce(prev_spike, false)) neg_other
FROM f GROUP BY meter_id;
SELECT 'T-Q04 rate mode vs plain SQL (thr 200 kWh/h)' AS id, count(*) meters,
  count(*) FILTER (WHERE (jr->>'spikes')::int <> p.spikes OR (jr->>'dips')::int <> p.dips OR (jr->>'negative_deltas')::int <> p.neg
                   OR (jr->>'negative_deltas_unexplained')::int <> p.neg_other) mismatch,
  sum((jr->>'spikes')::int) spikes, sum((jr->>'dips')::int) dips, sum((jr->>'negative_deltas_unexplained')::int) unexplained
FROM yq JOIN pr p USING (meter_id);
SELECT 'T-Q04 meters where modes differ' AS id, meter_id, jd->>'spikes' d_spikes, jr->>'spikes' r_spikes, jd->>'dips' d_dips, jr->>'dips' r_dips,
  jd->>'negative_deltas_unexplained' d_unexpl, jr->>'negative_deltas_unexplained' r_unexpl
FROM yq WHERE (jd->>'spikes', jd->>'dips', jd->>'negative_deltas_unexplained') IS DISTINCT FROM (jr->>'spikes', jr->>'dips', jr->>'negative_deltas_unexplained') ORDER BY meter_id;
-- parallel (plan + fingerprints only, no timing)
CREATE TEMP TABLE fp(mode text, h text) ON COMMIT DROP;
SET LOCAL max_parallel_workers_per_gather = 4;
SET LOCAL parallel_setup_cost = 0;
SET LOCAL parallel_tuple_cost = 0;
SET LOCAL min_parallel_table_scan_size = 0;
SET LOCAL enable_hashagg = off;
EXPLAIN (COSTS OFF) SELECT meter_id, quality_agg(ts, kwh, '20 min', 200, 'rate') FROM m.reading_15m GROUP BY meter_id;
INSERT INTO fp SELECT 'parallel', md5(string_agg(c, '|' ORDER BY meter_id)) FROM (SELECT meter_id, quality_agg(ts, kwh, '20 min', 200, 'rate')::text c FROM m.reading_15m GROUP BY meter_id) s;
SET LOCAL max_parallel_workers_per_gather = 0;
INSERT INTO fp SELECT 'serial', md5(string_agg(c, '|' ORDER BY meter_id)) FROM (SELECT meter_id, quality_agg(ts, kwh, '20 min', 200, 'rate')::text c FROM m.reading_15m GROUP BY meter_id) s;
SELECT 'T-Q04 parallel vs serial (rate)' AS id, a.h parallel_md5, b.h serial_md5, a.h = b.h AS same FROM fp a, fp b WHERE a.mode = 'parallel' AND b.mode = 'serial';
COMMIT;
