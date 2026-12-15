BEGIN;
SET LOCAL statement_timeout = '120s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 11_counter_hand.sql : T-C01..T-C09
CREATE TEMP TABLE h(t timestamptz, v float8, e bigint) ON COMMIT DROP;
INSERT INTO h VALUES ('2026-01-01 00:00',10,NULL),('2026-01-01 00:15',12,NULL),('2026-01-01 00:30',1,NULL),('2026-01-01 00:45',3,NULL);
SELECT 'T-C01 reset' AS id, delta(cs) AS delta, drops(cs), num_points(cs), delta(cs)=5 AND drops(cs)=1 AND num_points(cs)=4 AS ok FROM (SELECT counter_agg(t,v) cs FROM h) x
UNION ALL SELECT 'T-C01 reset explicit', delta(cs), drops(cs), num_points(cs), delta(cs)=5 FROM (SELECT counter_agg(t,v,'reset') cs FROM h) x
UNION ALL SELECT 'T-C02 ignore', delta(cs), drops(cs), num_points(cs), delta(cs)=4 AND drops(cs)=1 FROM (SELECT counter_agg(t,v,'ignore') cs FROM h) x;
-- T-C03 epoch
SELECT 'T-C03 epoch 0-restart' AS id, delta(cs), drops(cs), epoch_changes(cs), delta(cs)=9 AND drops(cs)=0 AND epoch_changes(cs)=1 AS ok
FROM (SELECT counter_agg(t,v,'reset',e) cs FROM (VALUES ('2026-01-01 00:00'::timestamptz,100::float8,1::bigint),('2026-01-01 00:15',105,1),('2026-01-01 02:00',0,2),('2026-01-01 02:15',4,2)) x(t,v,e)) y
UNION ALL SELECT 'T-C03 epoch 7.5-restart', delta(cs), drops(cs), epoch_changes(cs), delta(cs)=7.5 AND epoch_changes(cs)=1
FROM (SELECT counter_agg(t,v,'reset',e) cs FROM (VALUES ('2026-01-01 00:00'::timestamptz,100::float8,1::bigint),('2026-01-01 00:15',105,1),('2026-01-01 02:00',7.5,2),('2026-01-01 02:15',10,2)) x(t,v,e)) y
UNION ALL SELECT 'T-C03 same data no epoch (reset)', delta(cs), drops(cs), epoch_changes(cs), delta(cs)=5+7.5+2.5
FROM (SELECT counter_agg(t,v) cs FROM (VALUES ('2026-01-01 00:00'::timestamptz,100::float8),('2026-01-01 00:15',105),('2026-01-01 02:00',7.5),('2026-01-01 02:15',10)) x(t,v)) y;
-- T-C04 order independence, duplicates, conflict
SELECT 'T-C04 shuffled' AS id, (SELECT counter_agg(t,v) FROM (SELECT * FROM h ORDER BY v DESC) s)::text = (SELECT counter_agg(t,v) FROM (SELECT * FROM h ORDER BY t) s)::text AS ok
UNION ALL SELECT 'T-C04 exact duplicate collapsed', (SELECT num_points(counter_agg(t,v)) = 4 AND delta(counter_agg(t,v)) = 5 FROM (SELECT t,v FROM h UNION ALL SELECT t,v FROM h WHERE v=12) s);
SELECT 'T-C04 conflict' AS id, t.err($q$SELECT yunbao.counter_agg(t,v) FROM (VALUES ('2026-01-01 00:00'::timestamptz,1::float8),('2026-01-01 00:00',2)) x(t,v)$q$) AS result;
-- T-C05 rollup = direct
SELECT 'T-C05 split' AS id, delta(r) AS delta, num_points(r) n, drops(r), r::text = d::text AS same_as_direct
FROM (SELECT rollup(cs) r FROM (SELECT counter_agg(t,v) cs FROM h GROUP BY t < '2026-01-01 00:20') s) a,
     (SELECT counter_agg(t,v) d FROM h) b
UNION ALL SELECT 'T-C05 split at drop', delta(r), num_points(r), drops(r), r::text = d::text
FROM (SELECT rollup(cs) r FROM (SELECT counter_agg(t,v) cs FROM h GROUP BY t < '2026-01-01 00:40') s) a, (SELECT counter_agg(t,v) d FROM h) b
UNION ALL SELECT 'T-C05 shared boundary point', delta(r), num_points(r), drops(r), num_points(r)=4 AND delta(r)=5
FROM (SELECT rollup(cs) r FROM (SELECT counter_agg(t,v) cs FROM h WHERE t <= '2026-01-01 00:15' UNION ALL SELECT counter_agg(t,v) FROM h WHERE t >= '2026-01-01 00:15') s) a, (SELECT 1) b;
-- T-C06 rollup errors
SELECT 'T-C06 overlap' AS id, t.err($q$SELECT yunbao.rollup(cs) FROM (SELECT yunbao.counter_agg(t,v) cs FROM (VALUES ('2026-01-01 00:00'::timestamptz,1::float8),('2026-01-01 01:00',2)) x(t,v) UNION ALL SELECT yunbao.counter_agg(t,v) FROM (VALUES ('2026-01-01 00:30'::timestamptz,1.5::float8),('2026-01-01 02:00',3)) x(t,v)) s$q$) AS result
UNION ALL SELECT 'T-C06 policy mismatch', t.err($q$SELECT yunbao.rollup(cs) FROM (SELECT yunbao.counter_agg(t,v,'reset') cs FROM (VALUES ('2026-01-01 00:00'::timestamptz,1::float8)) x(t,v) UNION ALL SELECT yunbao.counter_agg(t,v,'ignore') FROM (VALUES ('2026-01-01 02:00'::timestamptz,3::float8)) x(t,v)) s$q$)
UNION ALL SELECT 'T-C06 boundary conflict', t.err($q$SELECT yunbao.rollup(cs) FROM (SELECT yunbao.counter_agg(t,v) cs FROM (VALUES ('2026-01-01 00:00'::timestamptz,1::float8),('2026-01-01 01:00',2)) x(t,v) UNION ALL SELECT yunbao.counter_agg(t,v) FROM (VALUES ('2026-01-01 01:00'::timestamptz,2.5::float8),('2026-01-01 02:00',3)) x(t,v)) s$q$);
-- T-C07 rate
SELECT 'T-C07 rate 1h' AS id, rate(cs) AS rate, delta(cs), rate(cs) = 1.0 AS ok FROM (SELECT counter_agg(t,v) cs FROM (VALUES ('2026-01-01 00:00'::timestamptz,0::float8),('2026-01-01 01:00',3600)) x(t,v)) y
UNION ALL SELECT 'T-C07 single point', rate(cs), delta(cs), rate(cs) IS NULL AND delta(cs)=0 FROM (SELECT counter_agg(t,v) cs FROM (VALUES ('2026-01-01 00:00'::timestamptz,5::float8)) x(t,v)) y;
-- T-C08 NULL / non-finite
SELECT 'T-C08 NULL rows skipped' AS id, (SELECT delta(counter_agg(t,v)) FROM (SELECT t,v FROM h UNION ALL SELECT NULL,7 UNION ALL SELECT '2026-01-01 01:00',NULL) s)::text AS result
UNION ALL SELECT 'T-C08 all NULL -> NULL', coalesce((SELECT counter_agg(t,v)::text FROM (VALUES (NULL::timestamptz,NULL::float8)) x(t,v)),'[NULL]')
UNION ALL SELECT 'T-C08 empty -> NULL', coalesce((SELECT counter_agg(t,v)::text FROM h WHERE false),'[NULL]')
UNION ALL SELECT 'T-C08 NaN', t.err($q$SELECT yunbao.counter_agg(t,v) FROM (VALUES ('2026-01-01'::timestamptz,'NaN'::float8)) x(t,v)$q$)
UNION ALL SELECT 'T-C08 infinite ts', t.err($q$SELECT yunbao.counter_agg(t,v) FROM (VALUES ('infinity'::timestamptz,1::float8)) x(t,v)$q$)
UNION ALL SELECT 'T-C08 negative under reset', t.err($q$SELECT yunbao.counter_agg(t,v) FROM (VALUES ('2026-01-01'::timestamptz,-1::float8)) x(t,v)$q$)
UNION ALL SELECT 'T-C08 negative under ignore ok', (SELECT delta(counter_agg(t,v,'ignore'))::text FROM (VALUES ('2026-01-01 00:00'::timestamptz,-3::float8),('2026-01-01 00:15',-1)) x(t,v))
UNION ALL SELECT 'T-C08 unknown policy', t.err($q$SELECT yunbao.counter_agg(t,v,'wrap') FROM (VALUES ('2026-01-01'::timestamptz,1::float8)) x(t,v)$q$)
UNION ALL SELECT 'T-C08 NULL policy = reset', (SELECT counter_policy(counter_agg(t,v,NULL)) FROM h);
-- T-C09 public format round-trip
SELECT 'T-C09' AS id, cs::text AS json_text, (cs::text)::counter_state::text = cs::text AS roundtrip_ok, (cs::text)::jsonb->>'v' AS v
FROM (SELECT counter_agg(t,v) cs FROM h) x;
SELECT 'T-C09 accessors' AS id, first_time(cs), last_time(cs), first_val(cs), last_val(cs), counter_policy(cs) FROM (SELECT counter_agg(t,v) cs FROM h) x;
SELECT 'T-C09 bad version' AS id, t.err($q$SELECT yunbao.delta('{"v":2,"policy":"reset","n":1,"first_ts":0,"first_val":1,"first_epoch":null,"last_ts":0,"last_val":1,"last_epoch":null,"delta":0,"drops":0,"epoch_changes":0}'::yunbao.counter_state)$q$) AS result;
COMMIT;
