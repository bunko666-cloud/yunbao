-- 10_install.sql : T-I01 install + load meter copy into yunbao01 (schema m) + test helper (schema t)
BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
CREATE EXTENSION yunbao;
SELECT extname, extversion, extnamespace::regnamespace FROM pg_extension WHERE extname = 'yunbao';
SELECT yunbao.yunbao_version();
SELECT p.prokind, count(*) FROM pg_proc p JOIN pg_depend d ON d.objid = p.oid AND d.classid = 'pg_proc'::regclass
 JOIN pg_extension e ON e.oid = d.refobjid AND e.extname = 'yunbao' WHERE d.deptype = 'e' GROUP BY 1 ORDER BY 1;
SELECT p.proname, pg_get_function_identity_arguments(p.oid) AS args, a.aggcombinefn <> 0 AS has_combine, p.proparallel
  FROM pg_proc p JOIN pg_aggregate a ON a.aggfnoid = p.oid WHERE p.pronamespace = 'yunbao'::regnamespace ORDER BY 1, 2;
SELECT t.typname FROM pg_type t WHERE t.typnamespace = 'yunbao'::regnamespace AND t.typtype = 'b' AND t.typname NOT LIKE '\_%' ORDER BY 1;
CREATE SCHEMA m;
CREATE TABLE m.meter (meter_id int PRIMARY KEY, meter_no text, kind text, contract_kw numeric, region text, installed_at timestamptz, load_scale float8, heavy bool, init_kwh float8);
CREATE TABLE m.reading_15m (meter_id int, ts timestamptz, kwh float8, PRIMARY KEY (meter_id, ts));
CREATE TABLE m.power_sample (meter_id int, ts timestamptz, kw float8, PRIMARY KEY (meter_id, ts));
CREATE TABLE m.inject_log (log_id int PRIMARY KEY, meter_id int, kind text, t0 timestamptz, t1 timestamptz, note text);
CREATE TABLE m.truth_daily (meter_id int, d date, true_kwh float8, true_avg_kw float8, true_max_kw float8, PRIMARY KEY (meter_id, d));
\copy m.meter FROM '/rustboy/2026/12/16/yunbao/tmp/m_meter.csv' WITH (FORMAT csv)
\copy m.reading_15m FROM '/rustboy/2026/12/16/yunbao/tmp/m_reading_15m.csv' WITH (FORMAT csv)
\copy m.power_sample FROM '/rustboy/2026/12/16/yunbao/tmp/m_power_sample.csv' WITH (FORMAT csv)
\copy m.inject_log FROM '/rustboy/2026/12/16/yunbao/tmp/m_inject_log.csv' WITH (FORMAT csv)
\copy m.truth_daily FROM '/rustboy/2026/12/16/yunbao/tmp/m_truth_daily.csv' WITH (FORMAT csv)
ANALYZE m.meter, m.reading_15m, m.power_sample, m.inject_log, m.truth_daily;
CREATE SCHEMA t;
-- t.err(sql): run sql, return 'ERROR: <message>' or 'no error'
CREATE FUNCTION t.err(q text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE q; RETURN 'no error';
EXCEPTION WHEN OTHERS THEN RETURN 'ERROR: ' || SQLERRM; END $$;
SELECT 'reading_15m' AS t, count(*) FROM m.reading_15m UNION ALL SELECT 'power_sample', count(*) FROM m.power_sample
 UNION ALL SELECT 'inject_log', count(*) FROM m.inject_log UNION ALL SELECT 'truth_daily', count(*) FROM m.truth_daily;
COMMIT;
