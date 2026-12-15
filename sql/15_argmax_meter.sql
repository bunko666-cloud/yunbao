BEGIN;
SET LOCAL statement_timeout = '120s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 15_argmax_meter.sql : T-A02
SELECT 'T-A02 arg_max(ts,kw)' id, count(*) meters, count(*) FILTER (WHERE y.t IS DISTINCT FROM p.ts) mismatch
FROM (SELECT meter_id, arg_max(ts, kw) t FROM m.power_sample GROUP BY 1) y
JOIN (SELECT DISTINCT ON (meter_id) meter_id, ts FROM m.power_sample ORDER BY meter_id, kw DESC, ts ASC) p USING (meter_id)
UNION ALL
SELECT 'T-A02 arg_min(ts,kw)', count(*), count(*) FILTER (WHERE y.t IS DISTINCT FROM p.ts)
FROM (SELECT meter_id, arg_min(ts, kw) t FROM m.power_sample GROUP BY 1) y
JOIN (SELECT DISTINCT ON (meter_id) meter_id, ts FROM m.power_sample ORDER BY meter_id, kw ASC, ts ASC) p USING (meter_id)
UNION ALL
SELECT 'T-A02 ties: arg_max(meter_id, round(kw)) per day', count(*), count(*) FILTER (WHERE y.a IS DISTINCT FROM p.meter_id)
FROM (SELECT date_trunc('day', ts) d, arg_max(meter_id, round(kw)::int) a FROM m.power_sample GROUP BY 1) y
JOIN (SELECT DISTINCT ON (date_trunc('day', ts)) date_trunc('day', ts) d, meter_id FROM m.power_sample ORDER BY date_trunc('day', ts), round(kw)::int DESC, meter_id ASC) p USING (d)
UNION ALL
SELECT 'T-A02 ties: arg_min(meter_id, round(kw)) per day', count(*), count(*) FILTER (WHERE y.a IS DISTINCT FROM p.meter_id)
FROM (SELECT date_trunc('day', ts) d, arg_min(meter_id, round(kw)::int) a FROM m.power_sample GROUP BY 1) y
JOIN (SELECT DISTINCT ON (date_trunc('day', ts)) date_trunc('day', ts) d, meter_id FROM m.power_sample ORDER BY date_trunc('day', ts), round(kw)::int ASC, meter_id ASC) p USING (d);
SELECT 'tie density' id, count(*) FILTER (WHERE c > 1) days_with_tied_max FROM (SELECT d, count(*) c FROM (SELECT date_trunc('day', ts) d, meter_id, round(kw)::int r, max(round(kw)::int) OVER (PARTITION BY date_trunc('day', ts)) mx FROM m.power_sample) z WHERE r = mx GROUP BY d) q;
COMMIT;
