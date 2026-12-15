-- 02_export_cmp_counter.sql : read-only export of toolkit counter_agg results (tstk01 meter.cmp_counter) for cross-check
BEGIN;
SET LOCAL statement_timeout = '60s';
SET LOCAL temp_file_limit = '100MB';
\copy (SELECT meter_id, truth_kwh, counter_agg_delta, naive_last_minus_first, resets FROM meter.cmp_counter) TO '/rustboy/2026/12/16/yunbao/tmp/m_cmp_counter.csv' WITH (FORMAT csv)
COMMIT;
