-- 01_export_from_tstk01.sql : read-only export of meter data from tstk01 to tmp/ (no writes to tstk01)
BEGIN;
SET LOCAL statement_timeout = '120s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
\copy meter.meter TO '/rustboy/2026/12/16/yunbao/tmp/m_meter.csv' WITH (FORMAT csv)
\copy meter.reading_15m TO '/rustboy/2026/12/16/yunbao/tmp/m_reading_15m.csv' WITH (FORMAT csv)
\copy meter.power_sample TO '/rustboy/2026/12/16/yunbao/tmp/m_power_sample.csv' WITH (FORMAT csv)
\copy meter.inject_log TO '/rustboy/2026/12/16/yunbao/tmp/m_inject_log.csv' WITH (FORMAT csv)
\copy meter.truth_daily TO '/rustboy/2026/12/16/yunbao/tmp/m_truth_daily.csv' WITH (FORMAT csv)
COMMIT;
