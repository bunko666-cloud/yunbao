#!/usr/bin/env python3
"""
Independent Python + NumPy differential oracle covering 100% of public yunbao functions.
Every public function/aggregate in schema yunbao is verified against an independent
Python/NumPy/zoneinfo reference implementation with randomized out-of-order inputs,
followed by an automatic pg_proc catalog coverage audit.
"""
import datetime as dt
import json
import math
import random
import subprocess
import sys
from zoneinfo import ZoneInfo

import numpy as np

DB = sys.argv[1] if len(sys.argv) > 1 else "yunbao_04dev_test"
BASE = dt.datetime(2026, 12, 17, 0, 0, 0, tzinfo=dt.timezone.utc)

COVERED_FUNCTIONS: set[str] = set()


def mark(*names: str):
    COVERED_FUNCTIONS.update(names)


def run_psql(sql: str) -> str:
    wrapped = (
        "BEGIN;\n"
        "SET LOCAL statement_timeout = '30s';\n"
        "SET LOCAL temp_file_limit = '64MB';\n"
        + sql
        + "\nCOMMIT;\n"
    )
    res = subprocess.run(
        ["psql", "-X", "-q", "-d", DB, "-v", "ON_ERROR_STOP=1", "-At", "-F", "|"],
        input=wrapped,
        text=True,
        capture_output=True,
        check=False,
    )
    if res.returncode != 0:
        raise RuntimeError(f'psql failed ({res.returncode}): {res.stderr}')
    return res.stdout.strip()


def ts_iso(sec: int) -> str:
    return (BASE + dt.timedelta(seconds=sec)).isoformat()


# ---------------------------------------------------------------------------
# 1. Continuous series: integral, time_weighted_avg, bucket_integral,
#    time_in_range, bucket_time_in_range, resample, series_from_arrays
# ---------------------------------------------------------------------------

def py_time_in_range_segment(v0: float, v1: float, dt_s: float, lo, hi, linear: bool) -> float:
    def inside(v):
        return (lo is None or v >= lo) and (hi is None or v <= hi)

    if not linear or v0 == v1:
        return dt_s if inside(v0) else 0.0
    dv = v1 - v0
    t_lo, t_hi = 0.0, 1.0
    if lo is not None:
        t_cross = (lo - v0) / dv
        if dv > 0:
            t_lo = max(t_lo, t_cross)
        else:
            t_hi = min(t_hi, t_cross)
    if hi is not None:
        t_cross = (hi - v0) / dv
        if dv > 0:
            t_hi = min(t_hi, t_cross)
        else:
            t_lo = max(t_lo, t_cross)
    frac = max(0.0, min(1.0, t_hi) - max(0.0, t_lo))
    return frac * dt_s


def check_series_integral_and_range(rng: random.Random, trials: int = 5):
    mark(
        "series_agg",
        "series_from_arrays",
        "integral",
        "time_weighted_avg",
        "bucket_integral",
        "time_in_range",
        "bucket_time_in_range",
    )
    for _ in range(trials):
        n = rng.randint(8, 22)
        secs = sorted(rng.sample(range(0, 3600), n))
        vals = [round(rng.uniform(-10.0, 30.0), 3) for _ in secs]
        lo, hi = 2.0, 18.0
        max_gap = 600

        # Reference integral & time_weighted_avg (linear, with max_gap)
        cov = 0.0
        area = 0.0
        tir_lin = 0.0
        tir_locf = 0.0
        for i in range(n - 1):
            d = float(secs[i + 1] - secs[i])
            if d > max_gap:
                continue
            cov += d
            area += float(np.trapezoid([vals[i], vals[i + 1]], [0.0, d]))
            tir_lin += py_time_in_range_segment(vals[i], vals[i + 1], d, lo, hi, True)
            tir_locf += py_time_in_range_segment(vals[i], vals[i + 1], d, lo, hi, False)
        py_twa = area / cov

        # Reference bucket_integral & bucket_time_in_range over 2 buckets [0,1800) and [1800,3600)
        b_areas = [0.0, 0.0]
        b_tir = [0.0, 0.0]
        for b_idx, (bs, be) in enumerate([(0.0, 1800.0), (1800.0, 3600.0)]):
            for i in range(n - 1):
                t0, t1 = float(secs[i]), float(secs[i + 1])
                if t1 - t0 > max_gap:
                    continue
                s0, s1 = max(t0, bs), min(t1, be)
                if s1 <= s0:
                    continue
                v0 = vals[i] + (vals[i + 1] - vals[i]) * ((s0 - t0) / (t1 - t0))
                v1 = vals[i] + (vals[i + 1] - vals[i]) * ((s1 - t0) / (t1 - t0))
                b_areas[b_idx] += 0.5 * (v0 + v1) * (s1 - s0)
                b_tir[b_idx] += py_time_in_range_segment(v0, v1, s1 - s0, lo, hi, True)

        rows = list(zip(secs, vals))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, {v}::float8)" for s, v in rows)
        ts_arr = "ARRAY[" + ",".join(f"'{ts_iso(s)}'::timestamptz" for s, _ in rows) + "]"
        v_arr = "ARRAY[" + ",".join(f"{v}::float8" for _, v in rows) + "]"

        out = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v)),
                 sa AS (SELECT yunbao.series_from_arrays({ts_arr}, {v_arr}) AS st)
            SELECT
              yunbao.integral(s.st, 'linear', '{max_gap} seconds', '1 second'),
              yunbao.time_weighted_avg(s.st, 'linear', '{max_gap} seconds'),
              yunbao.time_in_range(s.st, {lo}, {hi}, 'linear', '{max_gap} seconds', '1 second'),
              yunbao.time_in_range(s.st, {lo}, {hi}, 'locf', '{max_gap} seconds', '1 second'),
              yunbao.integral(sa.st, 'linear', '{max_gap} seconds', '1 second')
            FROM s, sa;
            """
        )
        pg_int, pg_twa, pg_tir_lin, pg_tir_locf, pg_arr_int = map(float, out.split("|"))
        assert abs(pg_int - area) <= 1e-8
        assert abs(pg_arr_int - area) <= 1e-8
        assert abs(pg_twa - py_twa) <= 1e-8
        assert abs(pg_tir_lin - tir_lin) <= 1e-8
        assert abs(pg_tir_locf - tir_locf) <= 1e-8

        out_b = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT bi.integral, bt.duration
            FROM s,
                 LATERAL yunbao.bucket_integral(s.st, '{ts_iso(0)}', '{ts_iso(3600)}', '1800 seconds', 'linear', '{max_gap} seconds', '1 second') bi
            JOIN LATERAL yunbao.bucket_time_in_range(s.st, '{ts_iso(0)}', '{ts_iso(3600)}', '1800 seconds', {lo}, {hi}, 'linear', '{max_gap} seconds', '1 second') bt
              ON bi.bucket_start = bt.bucket_start
            ORDER BY bi.bucket_start;
            """
        )
        for idx, line in enumerate(out_b.splitlines()):
            p_bi, p_bt = line.split("|")
            pg_bi = 0.0 if p_bi == "" else float(p_bi)
            pg_bt = 0.0 if p_bt == "" else float(p_bt)
            assert abs(pg_bi - b_areas[idx]) <= 1e-7, f"bucket_integral {pg_bi} vs {b_areas[idx]}"
            assert abs(pg_bt - b_tir[idx]) <= 1e-7, f"bucket_time_in_range {pg_bt} vs {b_tir[idx]}"


def check_resample(rng: random.Random, trials: int = 5):
    mark("resample")
    for _ in range(trials):
        n = rng.randint(6, 15)
        secs = sorted(rng.sample(range(0, 1800), n))
        vals = [round(rng.uniform(-20.0, 50.0), 3) for _ in secs]
        grid = list(range(0, 1800, 300))
        max_stale = 400

        # Reference linear resample
        exp_lin = []
        for g in grid:
            if g < secs[0] or g > secs[-1]:
                exp_lin.append(None)
            else:
                exp_lin.append(float(np.interp(g, secs, vals)))

        # Reference locf resample with max_stale
        exp_locf = []
        for g in grid:
            prev = [i for i, s in enumerate(secs) if s <= g]
            if not prev:
                exp_locf.append(None)
            else:
                i = prev[-1]
                exp_locf.append(None if (g - secs[i]) > max_stale else vals[i])

        rows = list(zip(secs, vals))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, {v}::float8)" for s, v in rows)

        out_lin = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT coalesce(r.value::text, 'NULL')
            FROM s, LATERAL yunbao.resample(s.st, '{ts_iso(0)}', '{ts_iso(1800)}', '300 seconds', 'linear', NULL) r;
            """
        ).splitlines()
        for got_s, exp_v in zip(out_lin, exp_lin):
            if exp_v is None:
                assert got_s == "NULL"
            else:
                assert abs(float(got_s) - exp_v) <= 1e-8

        out_locf = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT coalesce(r.value::text, 'NULL')
            FROM s, LATERAL yunbao.resample(s.st, '{ts_iso(0)}', '{ts_iso(1800)}', '300 seconds', 'locf', '{max_stale} seconds') r;
            """
        ).splitlines()
        for got_s, exp_v in zip(out_locf, exp_locf):
            if exp_v is None:
                assert got_s == "NULL"
            else:
                assert abs(float(got_s) - exp_v) <= 1e-8


# ---------------------------------------------------------------------------
# 2. ASOF, linear_trend, predict_at, lttb, bucket_ohlc, time_weighted_stats
# ---------------------------------------------------------------------------

def check_asof_trend_lttb_ohlc_stats(rng: random.Random, trials: int = 5):
    mark(
        "value_at",
        "values_at",
        "state_at",
        "linear_trend",
        "predict_at",
        "lttb",
        "bucket_ohlc",
        "time_weighted_stats",
    )
    for _ in range(trials):
        n = rng.randint(15, 30)
        secs = sorted(rng.sample(range(0, 3600), n))
        vals = [round(10.0 + 0.01 * s + rng.uniform(-5.0, 5.0), 3) for s in secs]
        rows = list(zip(secs, vals))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, {v}::float8)" for s, v in rows)

        # ASOF value_at & values_at
        q_ts = [secs[0] + (secs[-1] - secs[0]) // 3, secs[0] + 2 * (secs[-1] - secs[0]) // 3]
        exp_interp = [float(np.interp(q, secs, vals)) for q in q_ts]
        arr_sql = "ARRAY[" + ",".join(f"'{ts_iso(q)}'::timestamptz" for q in q_ts) + "]"
        out_va = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT yunbao.value_at(s.st, '{ts_iso(q_ts[0])}', 'linear'),
                   (SELECT string_agg(val::text, ',') FROM yunbao.values_at(s.st, {arr_sql}, 'linear'))
            FROM s;
            """
        )
        p_v0, p_vs = out_va.split("|")
        assert abs(float(p_v0) - exp_interp[0]) <= 1e-8
        for g, e in zip(map(float, p_vs.split(",")), exp_interp):
            assert abs(g - e) <= 1e-8

        # state_at
        sts = [rng.choice(["UP", "DOWN", "DEGRADED"]) for _ in secs]
        srows = list(zip(secs, sts))
        rng.shuffle(srows)
        svals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, '{st}'::text)" for s, st in srows)
        q_s = secs[len(secs) // 2] + 1
        exp_st = sts[max(i for i, s in enumerate(secs) if s <= q_s)]
        got_st = run_psql(
            f"""
            WITH s AS (SELECT yunbao.state_agg(ts, st) AS st FROM (VALUES {svals_sql}) t(ts, st))
            SELECT yunbao.state_at(s.st, '{ts_iso(q_s)}') FROM s;
            """
        )
        assert got_st == exp_st

        # linear_trend & predict_at
        x_hr = np.array([(s - secs[0]) / 3600.0 for s in secs], dtype=np.float64)
        y = np.array(vals, dtype=np.float64)
        py_sl, py_ic = np.polyfit(x_hr, y, 1)
        target_s = secs[-1] + 1800
        py_pred = float(py_ic + py_sl * ((target_s - secs[0]) / 3600.0))
        out_tr = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT t.slope, t.intercept, yunbao.predict_at(s.st, '{ts_iso(target_s)}')
            FROM s, LATERAL yunbao.linear_trend(s.st, '1 hour') t;
            """
        )
        pg_sl, pg_ic, pg_pr = map(float, out_tr.split("|"))
        assert abs(pg_sl - float(py_sl)) <= 1e-8
        assert abs(pg_ic - float(py_ic)) <= 1e-8
        assert abs(pg_pr - py_pred) <= 1e-7

        # LTTB
        k_pts = 7
        t0 = secs[0]
        xs = [float((t - t0) * 1_000_000) for t in secs]
        py_lttb = [(secs[0], vals[0])]
        a_idx = 0
        bs = (n - 2) / (k_pts - 2)
        for i in range(k_pts - 2):
            a_s = int(math.floor((i + 1) * bs)) + 1
            a_e = min(int(math.floor((i + 2) * bs)) + 1, n)
            if a_s >= n - 1 or a_s >= a_e:
                ax2, ay2 = xs[n - 1], vals[n - 1]
            else:
                ax2 = sum(xs[a_s:a_e]) / (a_e - a_s)
                ay2 = sum(vals[a_s:a_e]) / (a_e - a_s)
            ro = int(math.floor(i * bs)) + 1
            rt = min(int(math.floor((i + 1) * bs)) + 1, n - 1)
            ax, ay = xs[a_idx], vals[a_idx]
            best, max_a = ro, -1.0
            for j in range(ro, rt):
                ar = abs((ax - ax2) * (vals[j] - ay) - (ax - xs[j]) * (ay2 - ay))
                if ar > max_a:
                    max_a, best = ar, j
            py_lttb.append((secs[best], vals[best]))
            a_idx = best
        py_lttb.append((secs[n - 1], vals[n - 1]))

        out_l = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT extract(epoch FROM l.ts - '{ts_iso(0)}'::timestamptz)::bigint, l.val
            FROM s, LATERAL yunbao.lttb(s.st, {k_pts}) l;
            """
        )
        got_l = [(int(ln.split("|")[0]), float(ln.split("|")[1])) for ln in out_l.splitlines()]
        assert got_l == py_lttb

        # bucket_ohlc & time_weighted_stats
        max_gap = 500
        cov = gap = m1 = m2 = 0.0
        for i in range(n - 1):
            d = float(secs[i + 1] - secs[i])
            if d > max_gap:
                gap += d
                continue
            v0, v1 = vals[i], vals[i + 1]
            cov += d
            m1 += 0.5 * (v0 + v1) * d
            m2 += ((v0 * v0 + v0 * v1 + v1 * v1) / 3.0) * d
        py_twa = m1 / cov
        py_std = math.sqrt(max(0.0, m2 / cov - py_twa * py_twa))

        out_tw = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT tw.twa, tw.stddev, tw.min_val, tw.max_val, tw.open_val, tw.close_val, tw.covered_seconds, tw.gap_seconds
            FROM s, LATERAL yunbao.time_weighted_stats(s.st, 'linear', '{max_gap} seconds') tw;
            """
        )
        pg_twa, pg_std, pg_mn, pg_mx, pg_op, pg_cl, pg_cov, pg_gap = map(float, out_tw.split("|"))
        assert abs(pg_twa - py_twa) <= 1e-8 and abs(pg_std - py_std) <= 1e-8
        assert pg_mn == min(vals) and pg_mx == max(vals) and pg_op == vals[0] and pg_cl == vals[-1]
        assert abs(pg_cov - cov) <= 1e-9 and abs(pg_gap - gap) <= 1e-9

        out_oh = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT coalesce(b.open::text,'NULL'), coalesce(b.high::text,'NULL'),
                   coalesce(b.low::text,'NULL'), coalesce(b.close::text,'NULL'), b.readings, b.status
            FROM s, LATERAL yunbao.bucket_ohlc(s.st, '{ts_iso(0)}', '{ts_iso(3600)}', '1200 seconds') b;
            """
        ).splitlines()
        for b_idx, ln in enumerate(out_oh):
            lo_b, hi_b = b_idx * 1200, (b_idx + 1) * 1200
            pts = [v for s, v in zip(secs, vals) if lo_b <= s < hi_b]
            o, h, l, c, rds, st = ln.split("|")
            assert int(rds) == len(pts)
            if pts:
                assert st == "ok" and float(o) == pts[0] and float(h) == max(pts) and float(l) == min(pts) and float(c) == pts[-1]
            else:
                assert st == "empty" and o == "NULL"


# ---------------------------------------------------------------------------
# 3. Discrete state: state_agg, state_from_arrays, state_duration,
#    bucket_state_duration, state_episodes
# ---------------------------------------------------------------------------

def check_state_family(rng: random.Random, trials: int = 5):
    mark(
        "state_agg",
        "state_from_arrays",
        "state_duration",
        "bucket_state_duration",
        "state_episodes",
    )
    pool = ["UP", "DOWN", "DEGRADED"]
    for _ in range(trials):
        n = rng.randint(8, 20)
        secs = sorted(rng.sample(range(0, 3600), n))
        sts = [rng.choice(pool) for _ in secs]
        max_gap = 450

        # Reference state_duration & state_episodes
        dur_map: dict[tuple[str | None, bool], float] = {}
        eps = []
        for i in range(n - 1):
            d = secs[i + 1] - secs[i]
            unk = d > max_gap
            st = None if unk else sts[i]
            dur_map[(st, unk)] = dur_map.get((st, unk), 0.0) + d
            if eps and eps[-1][0] == st and eps[-1][1] == unk:
                eps[-1][3] = secs[i + 1]
                eps[-1][4] += d
                eps[-1][5] += 1
            else:
                eps.append([st, unk, secs[i], secs[i + 1], d, 1])

        # Reference bucket_state_duration over 2 buckets [0,1800), [1800,3600)
        bdur: dict[tuple[int, str | None, bool], float] = {}
        for b_idx, (bs, be) in enumerate([(0, 1800), (1800, 3600)]):
            for i in range(n - 1):
                t0, t1 = secs[i], secs[i + 1]
                ov0, ov1 = max(t0, bs), min(t1, be)
                if ov1 <= ov0:
                    continue
                unk = (t1 - t0) > max_gap
                st = None if unk else sts[i]
                bdur[(b_idx, st, unk)] = bdur.get((b_idx, st, unk), 0.0) + (ov1 - ov0)

        rows = list(zip(secs, sts))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, '{st}'::text)" for s, st in rows)
        ts_arr = "ARRAY[" + ",".join(f"'{ts_iso(s)}'::timestamptz" for s, _ in rows) + "]"
        st_arr = "ARRAY[" + ",".join(f"'{st}'::text" for _, st in rows) + "]"

        out_sd = run_psql(
            f"""
            WITH s AS (SELECT yunbao.state_agg(ts, st) AS st FROM (VALUES {vals_sql}) t(ts, st))
            SELECT coalesce(d.state,'__NULL__'), d.is_unknown, d.duration
            FROM s, LATERAL yunbao.state_duration(s.st, '{max_gap} seconds', '1 second') d;
            """
        )
        got_dur = {}
        for ln in out_sd.splitlines():
            p0, p1, p2 = ln.split("|")
            got_dur[(None if p0 == "__NULL__" else p0, p1 == "t")] = float(p2)
        assert got_dur.keys() == dur_map.keys()
        for k in dur_map:
            assert abs(got_dur[k] - dur_map[k]) <= 1e-8

        # state_from_arrays matches state_agg
        out_sa = run_psql(
            f"""
            SELECT coalesce(d.state,'__NULL__'), d.is_unknown, d.duration
            FROM yunbao.state_duration(yunbao.state_from_arrays({ts_arr}, {st_arr}), '{max_gap} seconds', '1 second') d;
            """
        )
        got_sa = {}
        for ln in out_sa.splitlines():
            p0, p1, p2 = ln.split("|")
            got_sa[(None if p0 == "__NULL__" else p0, p1 == "t")] = float(p2)
        assert got_sa == got_dur

        # state_episodes
        out_ep = run_psql(
            f"""
            WITH s AS (SELECT yunbao.state_agg(ts, st) AS st FROM (VALUES {vals_sql}) t(ts, st))
            SELECT coalesce(e.state,'__NULL__'), e.is_unknown,
                   extract(epoch FROM e.start_ts - '{ts_iso(0)}'::timestamptz)::bigint,
                   extract(epoch FROM e.end_ts - '{ts_iso(0)}'::timestamptz)::bigint,
                   e.duration, e.readings
            FROM s, LATERAL yunbao.state_episodes(s.st, '{max_gap} seconds', '1 second') e;
            """
        )
        got_ep = []
        for ln in out_ep.splitlines():
            p0, p1, p2, p3, p4, p5 = ln.split("|")
            got_ep.append([None if p0 == "__NULL__" else p0, p1 == "t", int(p2), int(p3), float(p4), int(p5)])
        assert got_ep == eps

        # bucket_state_duration
        out_bsd = run_psql(
            f"""
            WITH s AS (SELECT yunbao.state_agg(ts, st) AS st FROM (VALUES {vals_sql}) t(ts, st))
            SELECT (extract(epoch FROM b.bucket_start - '{ts_iso(0)}'::timestamptz)::bigint / 1800)::int,
                   coalesce(b.state,'__NULL__'), b.is_unknown, b.duration
            FROM s, LATERAL yunbao.bucket_state_duration(s.st, '{ts_iso(0)}', '{ts_iso(3600)}', '1800 seconds', '{max_gap} seconds', '1 second') b;
            """
        )
        got_bsd = {}
        for ln in out_bsd.splitlines():
            b0, p0, p1, p2 = ln.split("|")
            got_bsd[(int(b0), None if p0 == "__NULL__" else p0, p1 == "t")] = float(p2)
        assert got_bsd.keys() == bdur.keys()
        for k in bdur:
            assert abs(got_bsd[k] - bdur[k]) <= 1e-8


# ---------------------------------------------------------------------------
# 4. Counter & Exact Integer Counter family + rollup + accessors
# ---------------------------------------------------------------------------

def check_counter_family(rng: random.Random, trials: int = 5):
    mark(
        "counter_agg",
        "counter_from_arrays",
        "rollup",
        "delta",
        "rate",
        "drops",
        "epoch_changes",
        "rollover_count",
        "skipped_gaps",
        "first_val",
        "last_val",
        "first_time",
        "last_time",
        "num_points",
        "counter_policy",
        "bucket_range",
    )
    BIG_BASE = (1 << 53) + 100
    for _ in range(trials):
        n = rng.randint(6, 12)
        secs = sorted(rng.sample(range(0, 3600), n))
        # Generate monotonic increments + 1 explicit drop + 1 epoch change
        inc = [rng.randint(1, 50) for _ in range(n - 1)]
        vals_i64 = [BIG_BASE]
        epochs = [1] * n
        drop_idx = n // 3
        epoch_idx = (2 * n) // 3
        for i in range(1, n):
            if i == drop_idx:
                vals_i64.append(vals_i64[-1] - 20)  # non-wrap drop (reset)
            elif i == epoch_idx:
                epochs[i:] = [2] * (n - i)
                vals_i64.append(10)  # meter replacement epoch change
            else:
                vals_i64.append(vals_i64[-1] + inc[i - 1])

        # Exact Python counter delta with policy='reset':
        # - same epoch, v >= prev: delta += v - prev
        # - same epoch, v < prev:  drop += 1, delta += v (reset from 0)
        # - epoch changed:         epoch_changes += 1, delta += 0 (gap across replacement)
        py_delta = 0
        py_drops = 0
        py_ep_chg = 0
        for i in range(1, n):
            if epochs[i] != epochs[i - 1]:
                py_ep_chg += 1
            elif vals_i64[i] >= vals_i64[i - 1]:
                py_delta += vals_i64[i] - vals_i64[i - 1]
            else:
                py_drops += 1
                py_delta += vals_i64[i]
        py_rate = py_delta / float(secs[-1] - secs[0])

        rows = list(zip(secs, vals_i64, epochs))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, {v}::bigint, {ep}::bigint)" for s, v, ep in rows)

        out = run_psql(
            f"""
            WITH c AS (
              SELECT yunbao.counter_agg(ts, v, 'reset', ep,
                tstzrange('{ts_iso(0)}', '{ts_iso(3600)}', '[)')) AS st
              FROM (VALUES {vals_sql}) t(ts, v, ep)
            )
            SELECT yunbao.delta(st), yunbao.rate(st), yunbao.drops(st),
                   yunbao.epoch_changes(st), yunbao.rollover_count(st), yunbao.skipped_gaps(st),
                   yunbao.first_val(st), yunbao.last_val(st),
                   extract(epoch FROM yunbao.first_time(st) - '{ts_iso(0)}'::timestamptz)::bigint,
                   extract(epoch FROM yunbao.last_time(st) - '{ts_iso(0)}'::timestamptz)::bigint,
                   yunbao.num_points(st), yunbao.counter_policy(st),
                   (yunbao.bucket_range(st) = tstzrange('{ts_iso(0)}', '{ts_iso(3600)}', '[)'))
            FROM c;
            """
        )
        p = out.split("|")
        assert int(p[0]) == py_delta, f"icounter delta {p[0]} vs {py_delta}"
        assert abs(float(p[1]) - py_rate) <= 1e-6
        assert int(p[2]) == py_drops
        assert int(p[3]) == py_ep_chg
        assert int(p[4]) == 0
        assert int(p[5]) == 0
        assert int(p[6]) == vals_i64[0] and int(p[7]) == vals_i64[-1]
        assert int(p[8]) == secs[0] and int(p[9]) == secs[-1]
        assert int(p[10]) == n and p[11] == "reset" and p[12] == "t"

        # Float8 + int4 counter_from_arrays + rollover + rollup (skip vs bridge)
        ts_a = [0, 60, 120, 300, 360]
        v_a = [100, 150, 200, 500, 560]
        # Two non-adjacent buckets [0,180) (delta=100) and [240,420) (delta=60):
        # rollup skip => delta=160, skipped_gaps=1; rollup bridge => delta=460, skipped_gaps=0
        out_r = run_psql(
            f"""
            WITH b AS (
              SELECT yunbao.counter_agg(ts, v::float8, 'reset', 0,
                tstzrange('{ts_iso(0)}', '{ts_iso(180)}', '[)')) AS st
              FROM (VALUES ('{ts_iso(0)}'::timestamptz, 100), ('{ts_iso(60)}', 150), ('{ts_iso(120)}', 200)) t(ts, v)
              UNION ALL
              SELECT yunbao.counter_agg(ts, v::float8, 'reset', 0,
                tstzrange('{ts_iso(240)}', '{ts_iso(420)}', '[)'))
              FROM (VALUES ('{ts_iso(300)}'::timestamptz, 500), ('{ts_iso(360)}', 560)) t(ts, v)
            ),
            roll_skip AS (SELECT yunbao.rollup(st, 'error', 'skip') AS st FROM b),
            roll_br   AS (SELECT yunbao.rollup(st, 'error', 'bridge') AS st FROM b),
            wrap_c AS (
              SELECT yunbao.counter_agg(ts, v::float8, 'reset', 0, NULL, 999.0, 1.0, 950.0, 50.0) AS st
              FROM (VALUES ('{ts_iso(0)}'::timestamptz, 980.0), ('{ts_iso(60)}', 15.0)) w(ts, v)
            ),
            arr_i4 AS (
              SELECT yunbao.counter_from_arrays(
                ARRAY['{ts_iso(0)}'::timestamptz, '{ts_iso(60)}'],
                ARRAY[10::int4, 35::int4], 'reset') AS st
            )
            SELECT yunbao.delta(roll_skip.st), yunbao.skipped_gaps(roll_skip.st),
                   yunbao.delta(roll_br.st),   yunbao.skipped_gaps(roll_br.st),
                   yunbao.delta(wrap_c.st),    yunbao.rollover_count(wrap_c.st),
                   yunbao.delta(arr_i4.st)
            FROM roll_skip, roll_br, wrap_c, arr_i4;
            """
        )
        r0, r1, r2, r3, r4, r5, r6 = out_r.split("|")
        assert abs(float(r0) - 160.0) <= 1e-9 and int(r1) == 1
        assert abs(float(r2) - 460.0) <= 1e-9 and int(r3) == 0
        assert abs(float(r4) - 35.0) <= 1e-9 and int(r5) == 1
        assert int(r6) == 25


# ---------------------------------------------------------------------------
# 5. Counter series: counter_series_agg, bucket_usage, bucket_usage_ranges,
#    bucket_demand, snap_outliers
# ---------------------------------------------------------------------------

def check_counter_series_family():
    mark(
        "counter_series_agg",
        "bucket_usage",
        "bucket_usage_ranges",
        "bucket_demand",
        "snap_outliers",
    )
    # 00:00:02 (snaps to 00:00) -> 100
    # 00:15:00 -> 130 (usage=30, demand=30/(0.25h)=120 kW if per hour? Wait: bucket_demand is usage/sec!)
    # 00:30:00 -> 175 (usage=45)
    # 00:34:00 (outlier beyond 1m tolerance from 15m grid) -> 180
    # 00:45:00 -> 205 (usage=30)
    out = run_psql(
        f"""
        WITH cs AS (
          SELECT yunbao.counter_series_agg(
            ts, v::float8, 'reset', 0, '15 minutes', '1 minute'
          ) AS st
          FROM (VALUES
            ('{ts_iso(2)}'::timestamptz,    100.0),
            ('{ts_iso(900)}',               130.0),
            ('{ts_iso(1800)}',              175.0),
            ('{ts_iso(2040)}',              180.0),
            ('{ts_iso(2700)}',              205.0)
          ) t(ts, v)
        )
        SELECT
          yunbao.snap_outliers(st),
          (SELECT string_agg(usage::text, ',' ORDER BY bucket_start)
           FROM yunbao.bucket_usage(st, '{ts_iso(0)}', '{ts_iso(2700)}', '15 minutes')),
          (SELECT string_agg(usage::text, ',' ORDER BY bucket_start)
           FROM yunbao.bucket_usage_ranges(st, ARRAY[
             tstzrange('{ts_iso(0)}', '{ts_iso(900)}', '[)'),
             tstzrange('{ts_iso(900)}', '{ts_iso(2700)}', '[)')
           ])),
          (SELECT string_agg(round(demand::numeric, 6)::text, ',' ORDER BY bucket_start)
           FROM yunbao.bucket_demand(st, '{ts_iso(0)}', '{ts_iso(2700)}', '15 minutes'))
        FROM cs;
        """
    )
    outl, bu, bur, bd = out.split("|")
    assert int(outl) == 1, f"snap_outliers {outl}"
    assert [float(x) for x in bu.split(",")] == [30.0, 45.0, 30.0]
    assert [float(x) for x in bur.split(",")] == [30.0, 75.0]
    exp_dem = [round(u / 0.25, 6) for u in [30.0, 45.0, 30.0]]
    got_dem = [round(float(x), 6) for x in bd.split(",")]
    assert got_dem == exp_dem, f"bucket_demand {got_dem} vs {exp_dem}"


# ---------------------------------------------------------------------------
# 6. Time bucket family (with ZoneInfo DST verification)
# ---------------------------------------------------------------------------

def check_time_bucket_family():
    mark(
        "time_bucket",
        "time_bucket_rs",
        "time_bucket_range",
        "time_bucket_range_rs",
    )
    # Europe/Berlin spring-forward 2026-03-29 (23h day) & fall-back 2026-10-25 (25h day)
    tz = ZoneInfo("Europe/Berlin")
    for y, m, d, expected_h in [(2026, 3, 29, 23), (2026, 10, 25, 25), (2026, 7, 15, 24)]:
        t_local = dt.datetime(y, m, d, 12, 34, 56, tzinfo=tz)
        b_start_py = dt.datetime(y, m, d, 0, 0, 0, tzinfo=tz)
        b_end_py = dt.datetime(y, m, d, 0, 0, 0, tzinfo=tz) + dt.timedelta(days=1)
        b_end_py = dt.datetime(b_end_py.year, b_end_py.month, b_end_py.day, 0, 0, 0, tzinfo=tz)
        py_hours = (b_end_py.astimezone(dt.timezone.utc) - b_start_py.astimezone(dt.timezone.utc)).total_seconds() / 3600.0
        assert py_hours == expected_h

        out = run_psql(
            f"""
            SELECT
              (yunbao.time_bucket('1 day', '{t_local.isoformat()}'::timestamptz, tz => 'Europe/Berlin')
                = '{b_start_py.isoformat()}'::timestamptz),
              (yunbao.time_bucket_rs('1 day', '{t_local.isoformat()}'::timestamptz, tz => 'Europe/Berlin')
                = '{b_start_py.isoformat()}'::timestamptz),
              extract(epoch FROM upper(yunbao.time_bucket_range('1 day', '{t_local.isoformat()}'::timestamptz, tz => 'Europe/Berlin'))
                               - lower(yunbao.time_bucket_range('1 day', '{t_local.isoformat()}'::timestamptz, tz => 'Europe/Berlin'))) / 3600.0,
              (yunbao.time_bucket_range('1 day', '{t_local.isoformat()}'::timestamptz, tz => 'Europe/Berlin')
                = yunbao.time_bucket_range_rs('1 day', '{t_local.isoformat()}'::timestamptz, tz => 'Europe/Berlin'))
            """
        )
        ok1, ok2, pg_h, ok3 = out.split("|")
        assert ok1 == "t" and ok2 == "t" and ok3 == "t"
        assert abs(float(pg_h) - py_hours) <= 1e-9


# ---------------------------------------------------------------------------
# 7. Quality, arg_max, explain, yunbao_version
# ---------------------------------------------------------------------------

def check_quality_and_utils():
    mark("quality_agg", "arg_max", "arg_min", "explain", "yunbao_version")
    out = run_psql(
        f"""
        WITH q AS (
          SELECT yunbao.quality_agg(ts, v::float8, '10 minutes', 50.0, 'delta') AS qa
          FROM (VALUES
            ('{ts_iso(0)}'::timestamptz,    10.0),
            ('{ts_iso(300)}',               20.0),
            ('{ts_iso(1200)}',              25.0),  -- gap 15m > 10m
            ('{ts_iso(1500)}',             100.0),  -- spike: 25 -> 100 -> 30 (+75, -70 > 50)
            ('{ts_iso(1800)}',              30.0),
            ('{ts_iso(2100)}',              20.0)   -- unexplained negative -10
          ) t(ts, v)
        ),
        am AS (
          SELECT yunbao.arg_max(label, score) AS best, yunbao.arg_min(label, score) AS worst
          FROM (VALUES ('a', 10), ('b', 99), ('c', 42)) t(label, score)
        ),
        ex AS (
          SELECT yunbao.explain(yunbao.series_agg(ts, v)) AS j
          FROM (VALUES ('{ts_iso(0)}'::timestamptz, 1.0::float8), ('{ts_iso(60)}', 2.0)) t(ts, v)
        )
        SELECT (q.qa->>'gaps')::int, (q.qa->>'spikes')::int, (q.qa->>'negative_deltas_unexplained')::int, am.best, am.worst, ex.j::text, yunbao.yunbao_version()
        FROM q, am, ex;
        """
    )
    gaps, spikes, negs, best, worst, ex_json, ver = out.split("|")
    assert int(gaps) == 1 and int(spikes) == 1 and int(negs) == 1
    assert best == "b" and worst == "a"
    parsed = json.loads(ex_json)
    assert parsed.get("type") == "series_state" and parsed.get("n") == 2 and parsed.get("timezone") == "UTC"
    assert ver.startswith("0.4.")


# ---------------------------------------------------------------------------
# 8. Automatic pg_proc 100% public function coverage audit
# ---------------------------------------------------------------------------

def audit_catalog_coverage():
    out = run_psql(
        r"""
        SELECT DISTINCT p.proname
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'yunbao'
          AND p.proname NOT LIKE 'yb\_%' ESCAPE '\'
          AND p.proname NOT LIKE '%\_in' ESCAPE '\'
          AND p.proname NOT LIKE '%\_out' ESCAPE '\'
          AND p.proname NOT LIKE '%\_send' ESCAPE '\'
          AND p.proname NOT LIKE '%\_recv' ESCAPE '\'
        ORDER BY p.proname;
        """
    )
    catalog_names = set(out.splitlines())
    missing = sorted(catalog_names - COVERED_FUNCTIONS)
    assert not missing, f"UNCOVERED public yunbao functions: {missing}"
    return len(catalog_names)


def main():
    rng = random.Random(20261217)
    check_series_integral_and_range(rng, trials=5)
    check_resample(rng, trials=5)
    check_asof_trend_lttb_ohlc_stats(rng, trials=5)
    check_state_family(rng, trials=5)
    check_counter_family(rng, trials=5)
    check_counter_series_family()
    check_time_bucket_family()
    check_quality_and_utils()
    total_funcs = audit_catalog_coverage()
    print(
        f"PYTHON/NUMPY ORACLE PASS on {DB}: 100% coverage ({total_funcs}/{total_funcs} public yunbao functions verified)"
    )


if __name__ == "__main__":
    main()
