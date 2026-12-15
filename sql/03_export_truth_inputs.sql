-- 03_export_truth_inputs.sql : read-only export of generator inputs (zero_iv, h() definition) from tstk01 for truth rebuild in yunbao01
BEGIN;
SET LOCAL statement_timeout = '60s';
SET LOCAL temp_file_limit = '100MB';
\copy meter.zero_iv TO '/rustboy/2026/12/16/yunbao/tmp/m_zero_iv.csv' WITH (FORMAT csv)
\copy (SELECT pg_get_functiondef('meter.h'::regproc)) TO '/rustboy/2026/12/16/yunbao/tmp/m_h_def.txt'
COMMIT;
