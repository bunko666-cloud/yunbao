BEGIN;
SET LOCAL statement_timeout = '120s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 13_parallel.sql : T-P01 forced parallel vs serial (plan check only, no timing)
CREATE TABLE IF NOT EXISTS t.daily_state AS
SELECT meter_id, date_trunc('day', ts) d, counter_agg(ts, kwh) cs FROM m.reading_15m GROUP BY 1, 2;
ANALYZE t.daily_state;
SET LOCAL max_parallel_workers_per_gather = 4;
SET LOCAL parallel_setup_cost = 0;
SET LOCAL parallel_tuple_cost = 0;
SET LOCAL min_parallel_table_scan_size = 0;
SET LOCAL enable_hashagg = off;
EXPLAIN (COSTS OFF) SELECT meter_id, counter_agg(ts, kwh) FROM m.reading_15m GROUP BY meter_id;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT md5(string_agg(c, '|' ORDER BY meter_id)) FROM (SELECT meter_id, counter_agg(ts, kwh)::text c FROM m.reading_15m GROUP BY meter_id) s;
CREATE TEMP TABLE fp(mode text, what text, h text) ON COMMIT DROP;
INSERT INTO fp SELECT 'parallel','counter_agg', md5(string_agg(c, '|' ORDER BY meter_id)) FROM (SELECT meter_id, counter_agg(ts, kwh, 'reset')::text c FROM m.reading_15m GROUP BY meter_id) s;
INSERT INTO fp SELECT 'parallel','quality_agg', md5(string_agg(c, '|' ORDER BY meter_id)) FROM (SELECT meter_id, quality_agg(ts, kwh, '20 min', 50)::text c FROM m.reading_15m GROUP BY meter_id) s;
INSERT INTO fp SELECT 'parallel','series_agg', md5(string_agg(c, '|' ORDER BY meter_id)) FROM (SELECT meter_id, series_agg(ts, kw)::text c FROM m.power_sample GROUP BY meter_id) s;
INSERT INTO fp SELECT 'parallel','rollup', md5(string_agg(c, '|' ORDER BY meter_id)) FROM (SELECT meter_id, rollup(cs)::text c FROM t.daily_state GROUP BY meter_id) s;
INSERT INTO fp SELECT 'parallel','counter_agg_whole_table', counter_agg(ts, kwh)::text FROM m.reading_15m WHERE meter_id = 1;
EXPLAIN (COSTS OFF) SELECT meter_id, rollup(cs) FROM t.daily_state GROUP BY meter_id;
SET LOCAL max_parallel_workers_per_gather = 0;
INSERT INTO fp SELECT 'serial','counter_agg', md5(string_agg(c, '|' ORDER BY meter_id)) FROM (SELECT meter_id, counter_agg(ts, kwh, 'reset')::text c FROM m.reading_15m GROUP BY meter_id) s;
INSERT INTO fp SELECT 'serial','quality_agg', md5(string_agg(c, '|' ORDER BY meter_id)) FROM (SELECT meter_id, quality_agg(ts, kwh, '20 min', 50)::text c FROM m.reading_15m GROUP BY meter_id) s;
INSERT INTO fp SELECT 'serial','series_agg', md5(string_agg(c, '|' ORDER BY meter_id)) FROM (SELECT meter_id, series_agg(ts, kw)::text c FROM m.power_sample GROUP BY meter_id) s;
INSERT INTO fp SELECT 'serial','rollup', md5(string_agg(c, '|' ORDER BY meter_id)) FROM (SELECT meter_id, rollup(cs)::text c FROM t.daily_state GROUP BY meter_id) s;
INSERT INTO fp SELECT 'serial','counter_agg_whole_table', counter_agg(ts, kwh)::text FROM m.reading_15m WHERE meter_id = 1;
SELECT 'T-P01' AS id, a.what, left(a.h, 12) parallel_h, left(b.h, 12) serial_h, a.h = b.h AS same FROM fp a JOIN fp b ON a.what = b.what AND a.mode = 'parallel' AND b.mode = 'serial' ORDER BY 2;
COMMIT;
