BEGIN;
SET LOCAL statement_timeout = '120s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 14_argmax_hand.sql : T-A01
SELECT 'basic max' id, arg_max(a, v)::text got, 'y' expected FROM (VALUES ('x',1),('y',3),('z',2)) s(a,v)
UNION ALL SELECT 'basic min', arg_min(a, v)::text, 'x' FROM (VALUES ('x',1),('y',3),('z',2)) s(a,v)
UNION ALL SELECT 'tie max -> smaller arg', arg_max(a, v)::text, 'b' FROM (VALUES ('z',5),('b',5),('c',1)) s(a,v)
UNION ALL SELECT 'tie min -> smaller arg', arg_min(a, v)::text, 'b' FROM (VALUES ('z',1),('b',1),('c',5)) s(a,v)
UNION ALL SELECT 'tie, reversed input order', (SELECT arg_max(a, v) FROM (SELECT * FROM (VALUES ('z',5),('b',5),('c',1)) s(a,v) ORDER BY a DESC) q)::text, 'b'
UNION ALL SELECT 'NULL rows skipped', arg_max(a, v)::text, 'c' FROM (VALUES ('a',NULL),(NULL,9),('c',2)) s(a,v)
UNION ALL SELECT 'all NULL -> NULL', coalesce(arg_max(a, v)::text, '[NULL]'), '[NULL]' FROM (VALUES (NULL::text,NULL::int)) s(a,v)
UNION ALL SELECT 'timestamptz val', arg_max(a, v)::text, 'late' FROM (VALUES ('early','2026-01-01'::timestamptz),('late','2026-06-01')) s(a,v)
UNION ALL SELECT 'int arg, text val (collation)', arg_max(a, v)::text, '2' FROM (VALUES (1,'apple'),(2,'banana')) s(a,v)
UNION ALL SELECT 'numeric val', arg_max(a, v)::text, 'n2' FROM (VALUES ('n1',2::numeric),('n2',2.5)) s(a,v)
UNION ALL SELECT 'return type', pg_typeof(arg_max(t, v))::text, 'timestamp with time zone' FROM (VALUES ('2026-01-01'::timestamptz, 1.5::float8)) s(t,v)
UNION ALL SELECT 'empty -> NULL', coalesce(arg_max(a, v)::text,'[NULL]'), '[NULL]' FROM (VALUES ('x',1)) s(a,v) WHERE false;
SELECT 'running window' id, a, v, arg_max(a, v) OVER (ORDER BY k) running FROM (VALUES (1,'a',1),(2,'b',3),(3,'c',2)) s(k,a,v);
SELECT 'json arg' id, t.err($q$SELECT yunbao.arg_max(a, v) FROM (VALUES ('{"a":1}'::json, 1)) s(a,v)$q$) result
UNION ALL SELECT 'json val', t.err($q$SELECT yunbao.arg_max(v, a) FROM (VALUES ('{"a":1}'::json, 1)) s(a,v)$q$)
UNION ALL SELECT 'jsonb arg ok', (SELECT yunbao.arg_max(a, v)::text FROM (VALUES ('{"a":1}'::jsonb, 1),('{"b":2}', 2)) s(a,v));
COMMIT;
