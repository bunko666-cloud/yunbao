BEGIN;
SET LOCAL statement_timeout = '300s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 30_v03_install.sql : T-V02 reinstall yunbao 0.3.0 in yunbao01 (pre-release: drop + create; no tables use yunbao types)
SELECT 'tables using yunbao types (must be 0)' AS check_name, count(*) FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
 WHERE a.atttypid::regtype::text LIKE 'yunbao.%' AND c.relkind = 'r' AND a.attnum > 0;
DROP EXTENSION yunbao;
CREATE EXTENSION yunbao VERSION '0.3.0';
SELECT extname, extversion FROM pg_extension WHERE extname = 'yunbao';
SELECT 'T-V02 objects by kind' AS id, p.prokind, count(*) FROM pg_proc p JOIN pg_depend d ON d.objid = p.oid AND d.classid = 'pg_proc'::regclass
 JOIN pg_extension e ON e.oid = d.refobjid AND e.extname = 'yunbao' WHERE d.deptype = 'e' GROUP BY 2 ORDER BY 2;
SELECT 'T-V02 types' AS id, t.typname FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace WHERE n.nspname = 'yunbao' AND t.typtype = 'b' ORDER BY 2;
SELECT 'T-V02 new or changed public objects' AS id, p.oid::regprocedure::text AS obj, p.prokind, p.provolatile
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'yunbao' AND p.proname IN ('explain','quality_agg','rollup','counter_agg','counter_series_agg','snap_outliers','time_bucket_rs',
  'time_bucket_range_rs','bucket_range','skipped_gaps','bucket_usage','bucket_demand','yb_tz_transitions','time_bucket','time_bucket_range')
ORDER BY 2;
SELECT 'T-V02 yunbao_version()' AS id, yunbao_version();
COMMIT;
