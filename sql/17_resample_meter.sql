BEGIN;
SET LOCAL statement_timeout = '120s';
SET LOCAL temp_file_limit = '1GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 17_resample_meter.sql : T-R02 meter 1, 2 days of power_sample, 5-min grid, max_stale 30 min, vs plain SQL
CREATE TEMP TABLE pts ON COMMIT DROP AS SELECT ts, kw FROM m.power_sample WHERE meter_id = 1 AND ts >= '2026-11-01' AND ts < '2026-11-03';
CREATE TEMP TABLE ref ON COMMIT DROP AS
WITH g AS (SELECT generate_series('2026-11-01'::timestamptz, '2026-11-03'::timestamptz - interval '5 min', '5 min') t)
SELECT g.t, p.ts pts_, p.kw pkw, n.ts nts, n.kw nkw
FROM g LEFT JOIN LATERAL (SELECT ts, kw FROM pts WHERE ts <= g.t ORDER BY ts DESC LIMIT 1) p ON true
       LEFT JOIN LATERAL (SELECT ts, kw FROM pts WHERE ts > g.t ORDER BY ts LIMIT 1) n ON true;
CREATE TEMP TABLE plainr ON COMMIT DROP AS
SELECT t,
  CASE WHEN pts_ IS NULL THEN NULL WHEN t - pts_ <= interval '30 min' THEN pkw END AS locf,
  CASE WHEN pts_ = t THEN pkw WHEN pts_ IS NULL OR nts IS NULL THEN NULL WHEN nts - pts_ > interval '30 min' THEN NULL
       ELSE pkw + (nkw - pkw) * extract(epoch FROM t - pts_)::float8 / extract(epoch FROM nts - pts_)::float8 END AS lin
FROM ref;
CREATE TEMP TABLE ybr ON COMMIT DROP AS
SELECT l.ts t, l.value locf, n.value lin
FROM resample((SELECT series_agg(ts, kw) FROM pts), '2026-11-01', '2026-11-03', '5 min', 'locf', '30 min') l
JOIN resample((SELECT series_agg(ts, kw) FROM pts), '2026-11-01', '2026-11-03', '5 min', 'linear', '30 min') n USING (ts);
SELECT 'T-R02' id, (SELECT count(*) FROM pts) points, count(*) grid,
  count(*) FILTER (WHERE (y.locf IS NULL) <> (p.locf IS NULL)) locf_null_mismatch, max(abs(y.locf - p.locf)) locf_max_diff, count(*) FILTER (WHERE y.locf IS NULL) locf_nulls,
  count(*) FILTER (WHERE (y.lin IS NULL) <> (p.lin IS NULL)) lin_null_mismatch, max(abs(y.lin - p.lin)) lin_max_diff, count(*) FILTER (WHERE y.lin IS NULL) lin_nulls
FROM ybr y FULL JOIN plainr p USING (t);
COMMIT;
