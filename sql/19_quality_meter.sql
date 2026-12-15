BEGIN;
SET LOCAL statement_timeout = '120s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 19_quality_meter.sql : T-Q02 (max_gap 20 min, thr 50 kWh) vs plain SQL same rules and vs inject_log
CREATE TEMP TABLE yq ON COMMIT DROP AS SELECT meter_id, quality_agg(ts, kwh, '20 min', 50) j FROM m.reading_15m GROUP BY meter_id;
CREATE TEMP TABLE pq ON COMMIT DROP AS
WITH s AS (SELECT meter_id, ts, kwh, lag(ts) OVER w pts, lag(kwh) OVER w a, lag(kwh, 2) OVER w a2, lead(kwh) OVER w c
           FROM m.reading_15m WINDOW w AS (PARTITION BY meter_id ORDER BY ts)),
f AS (SELECT *, (kwh - a > 50 AND kwh - c > 50) AS spike, (a - kwh > 50 AND c - kwh > 50) AS dip,
             (a - a2 > 50 AND a - kwh > 50) AS prev_spike FROM s)
SELECT meter_id, count(*) n,
  count(*) FILTER (WHERE ts - pts > interval '20 min') gaps,
  count(*) FILTER (WHERE spike) spikes, count(*) FILTER (WHERE dip) dips,
  count(*) FILTER (WHERE kwh < a) neg,
  count(*) FILTER (WHERE kwh < a AND NOT coalesce(dip, false) AND NOT coalesce(prev_spike, false)) neg_other,
  extract(epoch FROM max(ts - pts)) max_gap_s
FROM f GROUP BY meter_id;
SELECT 'T-Q02 vs plain SQL' id, count(*) meters,
  count(*) FILTER (WHERE (j->>'points')::int <> p.n OR (j->>'gaps')::int <> p.gaps OR (j->>'spikes')::int <> p.spikes OR (j->>'dips')::int <> p.dips
                   OR (j->>'negative_deltas')::int <> p.neg OR (j->>'negative_deltas_unexplained')::int <> p.neg_other OR (j->>'max_gap_seconds')::float8 <> p.max_gap_s) mismatch,
  sum((j->>'gaps')::int) gaps, sum((j->>'spikes')::int) spikes, sum((j->>'dips')::int) dips,
  sum((j->>'negative_deltas')::int) neg, sum((j->>'negative_deltas_unexplained')::int) neg_unexplained
FROM yq JOIN pq p USING (meter_id);
SELECT 'T-Q02 vs inject_log' id, l.kind, count(*) injected,
  count(*) FILTER (WHERE CASE l.kind WHEN 'spike' THEN (y.j->>'spikes')::int > 0 WHEN 'glitch_zero' THEN (y.j->>'dips')::int > 0
                    WHEN 'replacement' THEN (y.j->>'negative_deltas_unexplained')::int > 0 END) detected_on_same_meter
FROM m.inject_log l JOIN yq y USING (meter_id) WHERE l.kind IN ('spike', 'glitch_zero', 'replacement') GROUP BY l.kind ORDER BY 2;
SELECT 'T-Q02 false positives' id, count(*) FILTER (WHERE (j->>'spikes')::int > 0 AND meter_id NOT IN (SELECT meter_id FROM m.inject_log WHERE kind='spike')) spike_fp,
  count(*) FILTER (WHERE (j->>'dips')::int > 0 AND meter_id NOT IN (SELECT meter_id FROM m.inject_log WHERE kind='glitch_zero')) dip_fp,
  count(*) FILTER (WHERE (j->>'negative_deltas_unexplained')::int > 0 AND meter_id NOT IN (SELECT meter_id FROM m.inject_log WHERE kind='replacement')) neg_fp
FROM yq;
SELECT 'T-Q02 sample meter 26' id, j FROM yq WHERE meter_id = 26;
COMMIT;
