BEGIN;
SET LOCAL statement_timeout = '120s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 12_counter_meter.sql (v2: reference SQL fixed, first row has no predecessor -> FILTER pk IS NOT NULL) : T-C10 (vs plain SQL + toolkit numbers), T-C11 (daily rollup), T-C12 (epoch vs truth)
CREATE TEMP TABLE tk(meter_id int, truth_kwh float8, tk_delta float8, naive float8, tk_resets bigint) ON COMMIT DROP;
\copy tk FROM '/rustboy/2026/12/16/yunbao/tmp/m_cmp_counter.csv' WITH (FORMAT csv)
CREATE TEMP TABLE r ON COMMIT DROP AS
SELECT r.meter_id, r.ts, r.kwh, coalesce(e.ep, 0)::bigint AS ep
FROM m.reading_15m r
LEFT JOIN LATERAL (SELECT count(*) ep FROM m.inject_log l WHERE l.meter_id = r.meter_id AND l.kind = 'replacement' AND l.t0 <= r.ts) e ON true;
ANALYZE r;
CREATE TEMP TABLE plain ON COMMIT DROP AS
WITH s AS (SELECT meter_id, ts, kwh, ep, lag(kwh) OVER w pk, lag(ep) OVER w pe FROM r WINDOW w AS (PARTITION BY meter_id ORDER BY ts))
SELECT meter_id, count(*) n,
  coalesce(sum(CASE WHEN kwh >= pk THEN kwh - pk ELSE kwh END) FILTER (WHERE pk IS NOT NULL), 0) reset_d,
  coalesce(sum(CASE WHEN kwh >= pk THEN kwh - pk ELSE 0 END), 0) ignore_d,
  count(*) FILTER (WHERE kwh < pk) drops,
  coalesce(sum(CASE WHEN ep <> pe THEN 0 WHEN kwh >= pk THEN kwh - pk ELSE kwh END) FILTER (WHERE pk IS NOT NULL), 0) epoch_d,
  count(*) FILTER (WHERE ep <> pe) epoch_changes,
  count(*) FILTER (WHERE ep = pe AND kwh < pk) epoch_drops
FROM s GROUP BY meter_id;
CREATE TEMP TABLE yb ON COMMIT DROP AS
SELECT meter_id, counter_agg(ts, kwh) c_r, counter_agg(ts, kwh, 'ignore') c_i, counter_agg(ts, kwh, 'reset', ep) c_e FROM r GROUP BY meter_id;
SELECT 'T-C10' AS id, count(*) meters,
  max(abs(delta(c_r) - p.reset_d)) max_diff_reset,
  max(abs(delta(c_i) - p.ignore_d)) max_diff_ignore,
  max(abs(delta(c_e) - p.epoch_d)) max_diff_epoch,
  count(*) FILTER (WHERE drops(c_r) <> p.drops OR drops(c_i) <> p.drops OR drops(c_e) <> p.epoch_drops OR epoch_changes(c_e) <> p.epoch_changes OR num_points(c_r) <> p.n) count_mismatch,
  sum(drops(c_r)) total_drops, sum(epoch_changes(c_e)) total_epoch_changes, sum(drops(c_e)) drops_with_epoch
FROM yb JOIN plain p USING (meter_id);
SELECT 'T-C10 vs toolkit 1.30.0 counter_agg (reset)' AS id, count(*) meters, max(abs(delta(c_r) - tk.tk_delta)) max_diff, count(*) FILTER (WHERE drops(c_r) <> tk.tk_resets) resets_mismatch,
  round(sum(delta(c_r))::numeric, 3) yb_total, round(sum(tk.tk_delta)::numeric, 3) tk_total
FROM yb JOIN tk USING (meter_id);
-- T-C11 daily states -> rollup
CREATE TEMP TABLE daily ON COMMIT DROP AS
SELECT meter_id, date_trunc('day', ts) d, counter_agg(ts, kwh) c_r, counter_agg(ts, kwh, 'ignore') c_i, counter_agg(ts, kwh, 'reset', ep) c_e FROM r GROUP BY 1, 2;
SELECT 'T-C11' AS id, (SELECT count(*) FROM daily) day_states, count(*) meters,
  max(abs(delta(x.r_r) - delta(y.c_r))) max_diff_reset, max(abs(delta(x.r_i) - delta(y.c_i))) max_diff_ignore, max(abs(delta(x.r_e) - delta(y.c_e))) max_diff_epoch,
  count(*) FILTER (WHERE num_points(x.r_r) <> num_points(y.c_r) OR drops(x.r_r) <> drops(y.c_r) OR epoch_changes(x.r_e) <> epoch_changes(y.c_e)) count_mismatch,
  round(sum(delta(x.r_r))::numeric, 3) rollup_total_reset, round(sum((SELECT sum(delta(c_r)) FROM daily dd WHERE dd.meter_id = x.meter_id)))::numeric naive_sum_of_daily_delta
FROM (SELECT meter_id, rollup(c_r) r_r, rollup(c_i) r_i, rollup(c_e) r_e FROM daily GROUP BY meter_id) x JOIN yb y USING (meter_id);
-- T-C12 replacement meters vs truth
SELECT 'T-C12' AS id, l.meter_id, l.note, round(t.truth::numeric, 2) truth,
  round(delta(y.c_r)::numeric, 2) reset_mode, round(delta(y.c_i)::numeric, 2) ignore_mode, round(delta(y.c_e)::numeric, 2) epoch_mode,
  round((delta(y.c_e) - t.truth)::numeric, 2) epoch_err, round((delta(y.c_r) - t.truth)::numeric, 2) reset_err, l.t1 - l.t0 AS gap
FROM m.inject_log l JOIN yb y USING (meter_id)
JOIN (SELECT meter_id, sum(true_kwh) truth FROM m.truth_daily GROUP BY 1) t USING (meter_id)
WHERE l.kind = 'replacement' ORDER BY l.meter_id;
SELECT 'T-C12 clean 80 meters' AS id, count(*) n, round(avg(abs(delta(y.c_r) - t.truth) / t.truth * 100)::numeric, 4) avg_err_pct, round(max(abs(delta(y.c_r) - t.truth) / t.truth * 100)::numeric, 4) max_err_pct
FROM yb y JOIN (SELECT meter_id, sum(true_kwh) truth FROM m.truth_daily GROUP BY 1) t USING (meter_id)
WHERE meter_id NOT IN (SELECT meter_id FROM m.inject_log WHERE kind IN ('replacement', 'glitch_zero', 'spike'));
COMMIT;
