BEGIN;
SET LOCAL statement_timeout = '600s';
SET LOCAL temp_file_limit = '3GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 20_v02_install_and_truth.sql : reinstall yunbao 0.2.0 in yunbao01 (pre-release: drop + create; my own test table t.daily_state dropped first)
-- and rebuild generator truth (5-minute load, same formula as the toolkit project's sql/50) into m.truth_kw15
DROP TABLE IF EXISTS t.daily_state;
DROP EXTENSION yunbao;
CREATE EXTENSION yunbao VERSION '0.2.0';
SELECT extname, extversion FROM pg_extension WHERE extname = 'yunbao';
SELECT p.prokind, count(*) FROM pg_proc p JOIN pg_depend d ON d.objid = p.oid AND d.classid = 'pg_proc'::regclass
 JOIN pg_extension e ON e.oid = d.refobjid AND e.extname = 'yunbao' WHERE d.deptype = 'e' GROUP BY 1 ORDER BY 1;
CREATE TABLE m.zero_iv (meter_id int, t0 timestamptz, t1 timestamptz, reason text, start_off float8, PRIMARY KEY (meter_id, t0));
\copy m.zero_iv FROM '/rustboy/2026/12/16/yunbao/tmp/m_zero_iv.csv' WITH (FORMAT csv)
CREATE FUNCTION m.h(salt bigint, a bigint, b bigint) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $function$ SELECT (('x' || substr(md5('20261216:' || salt || ':' || a || ':' || b), 1, 8))::bit(32)::bigint) / 4294967296.0 $function$;
CREATE TEMP TABLE kw5 ON COMMIT DROP AS
SELECT mm.meter_id, g.k, a.tt AS t,
  mm.contract_kw::float8 * mm.load_scale * p.prof * (0.75 + 0.5*m.h(10,mm.meter_id,g.k)) AS kw
FROM m.meter mm CROSS JOIN generate_series(0, 60*288-1) g(k)
 CROSS JOIN LATERAL (SELECT TIMESTAMPTZ '2026-10-16 00:00+08' + g.k * interval '5 minutes' AS tt) a
 CROSS JOIN LATERAL (SELECT (extract(hour FROM a.tt) + extract(minute FROM a.tt)/60.0)::float8 AS hr, extract(isodow FROM a.tt)::int AS dow) b
 CROSS JOIN LATERAL (SELECT CASE mm.kind
   WHEN 'residential' THEN 0.12 + 0.55*exp(-power(b.hr-20.5,2)/9.68) + (CASE WHEN b.dow<=5 THEN 0.25 ELSE 0.15 END)*exp(-power(b.hr-7.5,2)/2.88) + (CASE WHEN b.dow>5 THEN 0.2*exp(-power(b.hr-13,2)/8) ELSE 0 END)
   WHEN 'commercial' THEN 0.10 + CASE WHEN b.dow<=5 THEN 0.8/(1+exp(-(b.hr-8.5)*3))/(1+exp((b.hr-18.5)*3)) ELSE 0.12 END
   ELSE 0.25 + CASE WHEN b.dow<=5 THEN 0.7/(1+exp(-(b.hr-7.5)*3))/(1+exp((b.hr-17.5)*3)) ELSE 0.08 END END AS prof) p;
CREATE UNIQUE INDEX ON kw5 (meter_id, k);
UPDATE kw5 k SET kw = 0 WHERE EXISTS (SELECT 1 FROM m.zero_iv z WHERE z.meter_id = k.meter_id AND k.t >= z.t0 AND k.t < z.t1);
CREATE TABLE m.truth_kw15 AS SELECT meter_id, k/3 AS s, min(t) AS t0, avg(kw) AS kw, sum(kw) * 5.0/60 AS e FROM kw5 GROUP BY 1, 2;
ALTER TABLE m.truth_kw15 ADD PRIMARY KEY (meter_id, s);
CREATE TABLE m.rd AS SELECT x.meter_id, x.ts, x.kwh, x.r, TIMESTAMPTZ '2026-10-16 00:00+08' + x.r * interval '15 minutes' AS nom
FROM (SELECT meter_id, ts, kwh, round(extract(epoch FROM ts - TIMESTAMPTZ '2026-10-16 00:00+08') / 900.0)::int AS r FROM m.reading_15m) x;
ALTER TABLE m.rd ADD PRIMARY KEY (meter_id, r);
CREATE UNIQUE INDEX ON m.rd (meter_id, ts);
CREATE UNIQUE INDEX ON m.rd (meter_id, nom);
CREATE TABLE m.mclass AS SELECT meter_id, CASE WHEN meter_id IN (SELECT meter_id FROM m.inject_log WHERE kind IN ('glitch_zero','spike','replacement')) THEN 'dirty' ELSE 'clean' END AS cls FROM m.meter;
ANALYZE m.truth_kw15, m.rd, m.mclass, m.zero_iv;
SELECT 'truth vs truth_daily' AS check_name, count(*) n, max(abs(x.e - t.true_kwh)) max_abs_diff_kwh, max(abs(x.mx - t.true_max_kw)) max_abs_diff_kw
FROM (SELECT meter_id, date_trunc('day', t)::date d, sum(kw)*5.0/60 e, max(kw) mx FROM kw5 GROUP BY 1, 2) x JOIN m.truth_daily t USING (meter_id, d);
WITH c AS (SELECT meter_id, s+1 AS r, sum(e) OVER (PARTITION BY meter_id ORDER BY s) AS cum FROM m.truth_kw15)
SELECT 'clean readings vs cumulative truth' AS check_name, count(*) n_readings, max(abs(rd.kwh - mm.init_kwh - c.cum)) max_abs_diff_kwh
FROM m.rd JOIN c USING (meter_id, r) JOIN m.meter mm USING (meter_id) JOIN m.mclass k USING (meter_id) WHERE k.cls = 'clean';
SELECT cls, count(*) FROM m.mclass GROUP BY 1 ORDER BY 1;
SELECT 'jitter' AS check_name, min(extract(epoch FROM ts - nom)) min_s, max(extract(epoch FROM ts - nom)) max_s, count(*) FROM m.rd;
COMMIT;
