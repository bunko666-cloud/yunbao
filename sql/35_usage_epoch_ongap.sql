BEGIN;
SET LOCAL statement_timeout = '900s';
SET LOCAL temp_file_limit = '4GB';
SET LOCAL TimeZone = 'Asia/Taipei';
SET LOCAL search_path = yunbao, public;
\pset null '[NULL]'
-- 35_usage_epoch_ongap.sql : T-B08 hand cases (epoch_change, unknown_seconds, status priority, on_gap), T-B09 100 meters (10 replaced) vs pure SQL, T-B10 on_gap 'null' vs pure SQL
-- ===== T-B08 hand =====
CREATE TEMP TABLE h(t timestamptz, v float8, ep bigint) ON COMMIT DROP;
INSERT INTO h VALUES ('2026-01-01 00:00',100,0),('2026-01-01 00:15',105,0),('2026-01-01 00:30',2,1),('2026-01-01 00:45',4,1),('2026-01-01 02:00',9,1),('2026-01-01 02:15',10,1);
CREATE TEMP TABLE hs ON COMMIT DROP AS SELECT counter_series_agg(t, v, 'reset', ep) s FROM h;
CREATE TEMP TABLE hexp(bs text, usage float8, unknown float8, status text, usage_null float8) ON COMMIT DROP;
INSERT INTO hexp VALUES
 ('2025-12-31 23:45', NULL, NULL, 'no_data', NULL), ('2026-01-01 00:00', 5, 0, 'ok', 5), ('2026-01-01 00:15', 0, 900, 'epoch_change', 0),
 ('2026-01-01 00:30', 2, 0, 'ok', 2), ('2026-01-01 00:45', 1, 0, 'gap', NULL), ('2026-01-01 01:00', 1, 0, 'gap', NULL), ('2026-01-01 01:15', 1, 0, 'gap', NULL),
 ('2026-01-01 01:30', 1, 0, 'gap', NULL), ('2026-01-01 01:45', 1, 0, 'gap', NULL), ('2026-01-01 02:00', 1, 0, 'ok', 1), ('2026-01-01 02:15', NULL, NULL, 'no_data', NULL);
SELECT 'T-B08 grid' AS id, to_char(b.bucket_start, 'HH24:MI') bs, b.usage, b.unknown_seconds, b.status, n.usage usage_null, n.status status_null,
  (abs(coalesce(b.usage, -1) - coalesce(e.usage, -1)) < 1e-9 AND b.unknown_seconds IS NOT DISTINCT FROM e.unknown AND b.status = e.status
   AND abs(coalesce(n.usage, -1) - coalesce(e.usage_null, -1)) < 1e-9 AND n.status = e.status) AS ok
FROM hs CROSS JOIN LATERAL bucket_usage(s, '2025-12-31 23:45', '2026-01-01 02:30', '15 minutes', '20 minutes') b
JOIN LATERAL bucket_usage(s, '2025-12-31 23:45', '2026-01-01 02:30', '15 minutes', '20 minutes', 'null') n ON n.bucket_start = b.bucket_start
JOIN hexp e ON e.bs::timestamptz = b.bucket_start ORDER BY b.bucket_start;
SELECT 'T-B08 priority (tstzrange[])' AS id, b.idx, b.bucket_start::time || '-' || b.bucket_end::time AS bucket, b.usage, b.unknown_seconds, b.status, n.usage usage_null, x.expect,
  (b.status || ' ' || b.usage::text || ' ' || b.unknown_seconds::text || ' ' || coalesce(n.usage::text, 'NULL')) = x.expect AS ok
FROM hs CROSS JOIN LATERAL bucket_usage(s, ARRAY['[2026-01-01 00:15,2026-01-01 01:00)', '[2026-01-01 01:30,2026-01-01 02:30)', '[2026-01-01 02:00,2026-01-01 02:30)', '[2025-12-31 23:45,2026-01-01 00:30)']::tstzrange[], '20 minutes') b
JOIN LATERAL bucket_usage(s, ARRAY['[2026-01-01 00:15,2026-01-01 01:00)', '[2026-01-01 01:30,2026-01-01 02:30)', '[2026-01-01 02:00,2026-01-01 02:30)', '[2025-12-31 23:45,2026-01-01 00:30)']::tstzrange[], '20 minutes', 'null') n ON n.idx = b.idx
JOIN (VALUES (1, 'epoch_change 3 900 NULL'), (2, 'gap 3 0 NULL'), (3, 'partial 1 0 1'), (4, 'epoch_change 5 900 5')) x(idx, expect) ON x.idx = b.idx ORDER BY b.idx;
SELECT 'T-B08 demand' AS id, to_char(d.bucket_start, 'HH24:MI') bs, d.demand, d.status, dn.demand demand_null
FROM hs CROSS JOIN LATERAL bucket_demand(s, '2026-01-01 00:00', '2026-01-01 01:15', '15 minutes', '20 minutes') d
JOIN LATERAL bucket_demand(s, '2026-01-01 00:00', '2026-01-01 01:15', '15 minutes', '20 minutes', 'null') dn ON dn.bucket_start = d.bucket_start ORDER BY 2;
SELECT 'T-B08 on_gap errors / NULL' AS id, v.id2, t.err(v.q) result FROM (VALUES
 ('null without max_gap', $q$SELECT * FROM yunbao.bucket_usage((SELECT s FROM hs), '2026-01-01 00:00', '2026-01-01 01:00', '15 minutes', NULL, 'null')$q$),
 ('unknown on_gap', $q$SELECT * FROM yunbao.bucket_usage((SELECT s FROM hs), '2026-01-01 00:00', '2026-01-01 01:00', '15 minutes', '20 minutes', 'zero')$q$),
 ('demand null without max_gap', $q$SELECT * FROM yunbao.bucket_demand((SELECT s FROM hs), '2026-01-01 00:00', '2026-01-01 01:00', '15 minutes', NULL, 'null')$q$),
 ('array version null without max_gap', $q$SELECT * FROM yunbao.bucket_usage((SELECT s FROM hs), ARRAY['[2026-01-01 00:00,2026-01-01 01:00)']::tstzrange[], NULL, 'null')$q$),
 ('named arg on_gap => interpolate', $q$SELECT * FROM yunbao.bucket_usage((SELECT s FROM hs), '2026-01-01 00:00', '2026-01-01 01:00', '15 minutes', on_gap => 'interpolate')$q$)) v(id2, q);
SELECT 'T-B08 on_gap NULL = interpolate' AS id, count(*) buckets, count(*) FILTER (WHERE a.usage IS DISTINCT FROM b.usage OR a.status <> b.status) differ
FROM hs CROSS JOIN LATERAL bucket_usage(s, '2025-12-31 23:45', '2026-01-01 02:30', '15 minutes', '20 minutes', NULL) a
JOIN LATERAL bucket_usage(s, '2025-12-31 23:45', '2026-01-01 02:30', '15 minutes', '20 minutes', 'interpolate') b ON a.bucket_start = b.bucket_start;
-- ===== data: 100 meters, epoch = number of replacements before the reading (same as sql/23) =====
CREATE TEMP TABLE r ON COMMIT DROP AS
SELECT r.meter_id, r.ts, r.kwh, coalesce(e.ep, 0)::bigint AS ep
FROM m.rd r LEFT JOIN LATERAL (SELECT count(*) ep FROM m.inject_log l WHERE l.meter_id = r.meter_id AND l.kind = 'replacement' AND l.t0 <= r.ts) e ON true;
ANALYZE r;
CREATE TEMP TABLE ms ON COMMIT DROP AS
SELECT meter_id, counter_series_agg(ts, kwh, 'reset', ep) s, delta(counter_agg(ts, kwh, 'reset', ep)) d, max(ep) > 0 AS replaced FROM r GROUP BY 1;
CREATE TEMP TABLE bi ON COMMIT DROP AS
SELECT ms.meter_id, ms.replaced, round(extract(epoch FROM b.bucket_start - TIMESTAMPTZ '2026-10-16 00:00+08') / 900)::int k, b.usage, b.readings, b.unknown_seconds, b.status
FROM ms CROSS JOIN LATERAL bucket_usage(ms.s, '2026-10-16 00:00+08', '2026-12-15 00:15+08', '15 minutes', '20 minutes') b;
CREATE TEMP TABLE bn ON COMMIT DROP AS
SELECT ms.meter_id, round(extract(epoch FROM b.bucket_start - TIMESTAMPTZ '2026-10-16 00:00+08') / 900)::int k, b.usage, b.status
FROM ms CROSS JOIN LATERAL bucket_usage(ms.s, '2026-10-16 00:00+08', '2026-12-15 00:15+08', '15 minutes', '20 minutes', 'null') b;
-- pure SQL: reading pairs -> the 15-minute buckets each pair overlaps (open bucket), then per-bucket flags
CREATE TEMP TABLE pr ON COMMIT DROP AS
SELECT meter_id, lag(ts) OVER w tp, ts ti, lag(ep) OVER w epp, ep epi FROM r WINDOW w AS (PARTITION BY meter_id ORDER BY ts);
DELETE FROM pr WHERE tp IS NULL;
CREATE TEMP TABLE pb ON COMMIT DROP AS
SELECT p.meter_id, g.k, max(extract(epoch FROM p.ti - p.tp)) max_span, bool_or(p.epp <> p.epi) has_ep,
  sum(CASE WHEN p.epp <> p.epi THEN extract(epoch FROM least(p.ti, b0 + interval '15 minutes') - greatest(p.tp, b0)) ELSE 0 END) unknown
FROM pr p
CROSS JOIN LATERAL generate_series(greatest(0, floor(extract(epoch FROM p.tp - TIMESTAMPTZ '2026-10-16 00:00+08') / 900)::int),
                                   least(5760, ceil(extract(epoch FROM p.ti - TIMESTAMPTZ '2026-10-16 00:00+08') / 900)::int - 1)) g(k)
CROSS JOIN LATERAL (SELECT TIMESTAMPTZ '2026-10-16 00:00+08' + g.k * interval '15 minutes' b0) z
GROUP BY 1, 2;
CREATE TEMP TABLE fl ON COMMIT DROP AS SELECT meter_id, min(ts) f, max(ts) l FROM r GROUP BY 1;
CREATE TEMP TABLE sq ON COMMIT DROP AS
SELECT bi.meter_id, bi.k,
  CASE WHEN b0 + interval '15 minutes' <= fl.f OR b0 >= fl.l THEN 'no_data' WHEN pb.has_ep THEN 'epoch_change' WHEN pb.max_span > 1200 THEN 'gap'
       WHEN b0 < fl.f OR b0 + interval '15 minutes' > fl.l THEN 'partial' ELSE 'ok' END AS status,
  CASE WHEN b0 + interval '15 minutes' <= fl.f OR b0 >= fl.l THEN NULL ELSE coalesce(pb.unknown, 0) END AS unknown,
  coalesce(pb.max_span > 1200, false) AS crosses_gap
FROM bi JOIN fl USING (meter_id) LEFT JOIN pb USING (meter_id, k)
CROSS JOIN LATERAL (SELECT TIMESTAMPTZ '2026-10-16 00:00+08' + bi.k * interval '15 minutes' b0) z;
-- ===== T-B09 =====
SELECT 'T-B09 status / unknown_seconds vs pure SQL' AS id, bi.replaced, count(DISTINCT bi.meter_id) meters, count(*) buckets,
  count(*) FILTER (WHERE bi.status <> sq.status) status_differ, count(*) FILTER (WHERE bi.unknown_seconds IS DISTINCT FROM sq.unknown AND NOT abs(bi.unknown_seconds - sq.unknown) < 1e-6) unknown_differ,
  count(*) FILTER (WHERE bi.status = 'epoch_change') epoch_change_buckets, count(*) FILTER (WHERE sq.status = 'epoch_change') sql_epoch_change_buckets,
  sum(bi.unknown_seconds) sum_unknown_s, sum(sq.unknown) sql_sum_unknown_s
FROM bi JOIN sq USING (meter_id, k) GROUP BY 2 ORDER BY 2;
SELECT 'T-B09 status counts (max_gap 20 min, all 100 meters)' AS id, status, count(*) FROM bi GROUP BY 2 ORDER BY 2;
SELECT 'T-B09 replacements: inject_log vs epoch steps' AS id, (SELECT count(*) FROM m.inject_log WHERE kind = 'replacement') inject_rows,
  (SELECT count(*) FROM pr WHERE epp <> epi) epoch_steps, (SELECT count(DISTINCT meter_id) FROM pr WHERE epp <> epi) meters_with_step;
SELECT 'T-B09 sum(usage) = delta(counter_agg with epoch)' AS id, x.replaced, count(*) meters, max(abs(x.su - ms.d)) max_abs_diff, max(abs(x.su - ms.d) / nullif(ms.d, 0)) max_rel_diff, round(sum(ms.d)::numeric, 3) total_delta
FROM (SELECT meter_id, replaced, sum(usage) su FROM bi GROUP BY 1, 2) x JOIN ms USING (meter_id) GROUP BY 2 ORDER BY 2;
SELECT 'T-B09 epoch_change buckets: usage of the replacement step' AS id, count(*) buckets, count(*) FILTER (WHERE usage IS NULL) usage_null, round(min(unknown_seconds)::numeric, 1) min_unknown_s, round(max(unknown_seconds)::numeric, 1) max_unknown_s
FROM bi WHERE status = 'epoch_change';
-- ===== T-B10 =====
SELECT 'T-B10 on_gap null vs pure SQL' AS id, count(*) buckets,
  count(*) FILTER (WHERE bn.usage IS NULL AND bn.status <> 'no_data') null_not_no_data, count(*) FILTER (WHERE sq.crosses_gap) sql_crossing,
  count(*) FILTER (WHERE (bn.usage IS NULL AND bn.status <> 'no_data') <> sq.crosses_gap) position_differ,
  count(*) FILTER (WHERE bn.status <> bi.status) status_differ_between_modes,
  count(*) FILTER (WHERE bn.usage IS NOT NULL AND bn.usage IS DISTINCT FROM bi.usage) nonnull_usage_differ,
  count(*) FILTER (WHERE sq.crosses_gap AND bi.status = 'epoch_change') crossing_with_epoch_status,
  count(*) FILTER (WHERE bi.status = 'gap' AND NOT sq.crosses_gap) gap_status_without_crossing
FROM bi JOIN bn USING (meter_id, k) JOIN sq USING (meter_id, k);
SELECT 'T-B10 sums: interpolate = delta, null < delta' AS id, round(sum(bi.usage)::numeric, 3) interpolate_sum, round(sum(bn.usage)::numeric, 3) null_sum, round((SELECT sum(d) FROM ms)::numeric, 3) total_delta,
  round(sum(bi.usage) FILTER (WHERE bn.usage IS NULL AND bn.status <> 'no_data')::numeric, 3) usage_left_out
FROM bi JOIN bn USING (meter_id, k);
CREATE TEMP TABLE dm ON COMMIT DROP AS
SELECT ms.meter_id, round(extract(epoch FROM d.bucket_start - TIMESTAMPTZ '2026-10-16 00:00+08') / 900)::int k, d.demand, d.status, dn.demand demand_null, dn.status status_null
FROM ms CROSS JOIN LATERAL bucket_demand(ms.s, '2026-10-16 00:00+08', '2026-12-15 00:15+08', '15 minutes', '20 minutes') d
JOIN LATERAL bucket_demand(ms.s, '2026-10-16 00:00+08', '2026-12-15 00:15+08', '15 minutes', '20 minutes', 'null') dn ON dn.bucket_start = d.bucket_start;
SELECT 'T-B10 demand follows usage' AS id, count(*) buckets,
  count(*) FILTER (WHERE dm.status <> bi.status OR dm.status_null <> bi.status) status_differ,
  count(*) FILTER (WHERE (dm.demand_null IS NULL) <> (bn.usage IS NULL)) null_position_differ,
  max(abs(dm.demand - bi.usage * 4)) max_abs_demand_minus_4x_usage
FROM dm JOIN bi USING (meter_id, k) JOIN bn USING (meter_id, k);
COMMIT;
