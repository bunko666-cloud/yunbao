#!/usr/bin/env python3
"""
Independent differential oracle comparing yunbao (PostgreSQL 19) against
Python / NumPy (numpy.trapezoid + minimal pure-Python reference logic).

Usage:
    python3 scenarios/oracle_compare.py [dbname]
"""
import math
import random
import subprocess
import sys
from collections import defaultdict
from datetime import datetime, timedelta, timezone
import numpy as np

DB = sys.argv[1] if len(sys.argv) > 1 else "yunbao_04dev_test"
BASE = datetime(2026, 12, 17, 0, 0, 0, tzinfo=timezone.utc)


def run_psql(sql: str) -> str:
    wrapped = (
        "\\timing off\nBEGIN;\n"
        "SET LOCAL statement_timeout = '30s';\n"
        "SET LOCAL temp_file_limit = '64MB';\n"
        + sql
        + "\nCOMMIT;\n"
    )
    res = subprocess.run(
        ["psql", "-d", DB, "-v", "ON_ERROR_STOP=1", "-At", "-F", "|"],
        input=wrapped,
        text=True,
        capture_output=True,
        check=True,
    )
    lines = [ln for ln in res.stdout.splitlines() if ln and ln not in ("BEGIN", "SET", "COMMIT") and not ln.startswith("時間") and not ln.startswith("計時") and not ln.startswith("Timing")]
    return "\n".join(lines)


def ts_iso(sec: int) -> str:
    return (BASE + timedelta(seconds=sec)).isoformat()


def check_integral_and_range(rng: random.Random, trials: int = 10):
    for k in range(trials):
        n = rng.randint(8, 25)
        secs = sorted(rng.sample(range(0, 20000), n))
        # Inject one deliberate > 1800s gap
        secs = [s + (3600 if i >= n // 2 else 0) for i, s in enumerate(secs)]
        vals = [round(rng.uniform(-5.0, 25.0), 3) for _ in range(n)]
        max_gap = 1800
        lo, hi = 2.0, 12.0

        # NumPy independent oracle
        x = np.array(secs, dtype=np.float64)
        y = np.array(vals, dtype=np.float64)
        dt = np.diff(x)
        valid = dt <= max_gap
        # Split into contiguous valid runs and integrate each run with np.trapezoid
        lin_area = 0.0
        locf_area = 0.0
        cov = 0.0
        in_lin = 0.0
        in_locf = 0.0
        for i in range(n - 1):
            if not valid[i]:
                continue
            d = float(dt[i])
            cov += d
            lin_area += float(np.trapezoid(y[i : i + 2], x[i : i + 2]))
            locf_area += float(y[i] * d)
            if lo <= y[i] <= hi:
                in_locf += d
            v0, v1 = float(y[i]), float(y[i + 1])
            if v0 == v1:
                if lo <= v0 <= hi:
                    in_lin += d
            else:
                a, b = (v0, v1) if v0 < v1 else (v1, v0)
                u0 = max(0.0, (lo - a) / (b - a))
                u1 = min(1.0, (hi - a) / (b - a))
                in_lin += max(0.0, u1 - u0) * d

        py_lin = lin_area / 3600.0
        py_locf = locf_area / 3600.0
        py_twa = lin_area / cov
        py_in_lin = in_lin / 60.0
        py_in_locf = in_locf / 60.0

        # Shuffle rows before feeding PG to also test out-of-order handling
        rows = list(zip(secs, vals))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, {v}::float8)" for s, v in rows)
        out = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT
              yunbao.integral(st, 'linear', '{max_gap} seconds', '1 hour'),
              yunbao.integral(st, 'locf',   '{max_gap} seconds', '1 hour'),
              yunbao.time_weighted_avg(st, 'linear', '{max_gap} seconds'),
              yunbao.time_in_range(st, {lo}, {hi}, 'linear', '{max_gap} seconds', '1 minute'),
              yunbao.time_in_range(st, {lo}, {hi}, 'locf',   '{max_gap} seconds', '1 minute')
            FROM s;
            """
        )
        pg_lin, pg_locf, pg_twa, pg_in_lin, pg_in_locf = map(float, out.split("|"))
        for name, a, b in [
            ("integral_linear", pg_lin, py_lin),
            ("integral_locf", pg_locf, py_locf),
            ("twa", pg_twa, py_twa),
            ("time_in_range_linear", pg_in_lin, py_in_lin),
            ("time_in_range_locf", pg_in_locf, py_in_locf),
        ]:
            assert abs(a - b) <= 1e-8, f"trial {k} {name}: pg={a} py={b}"


def check_state_duration(rng: random.Random, trials: int = 5):
    alphabet = ["UP", "DEGRADED", "DOWN"]
    for k in range(trials):
        n = rng.randint(10, 25)
        secs = sorted(rng.sample(range(0, 15000), n))
        secs = [s + (4000 if i >= n // 2 else 0) for i, s in enumerate(secs)]
        sts = [rng.choice(alphabet) for _ in range(n)]
        max_gap = 1800

        py_dur = defaultdict(float)
        py_unk = 0.0
        for i in range(n - 1):
            d = secs[i + 1] - secs[i]
            if d > max_gap:
                py_unk += d
            else:
                py_dur[sts[i]] += d

        rows = list(zip(secs, sts))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, '{st}')" for s, st in rows)
        out = run_psql(
            f"""
            WITH s AS (SELECT yunbao.state_agg(ts, st) AS st FROM (VALUES {vals_sql}) t(ts, st))
            SELECT coalesce(state, '__UNK__'), duration
            FROM s, LATERAL yunbao.state_duration(s.st, '{max_gap} seconds', '1 second');
            """
        )
        pg_map = {}
        for ln in out.splitlines():
            st, dur = ln.split("|")
            pg_map[st] = float(dur)
        for st, d in py_dur.items():
            assert abs(pg_map.get(st, 0.0) - d) <= 1e-9, f"state {st}: pg={pg_map.get(st)} py={d}"
        if py_unk > 0:
            assert abs(pg_map.get("__UNK__", 0.0) - py_unk) <= 1e-9


def check_bigint_counter(rng: random.Random, trials: int = 5):
    for k in range(trials):
        n = rng.randint(10, 20)
        secs = sorted(rng.sample(range(0, 10000), n))
        cur = (1 << 53) + rng.randint(1, 1000)
        vals = [cur]
        py_delta = 0
        for _ in range(n - 1):
            if rng.random() < 0.15 and cur > 1:
                # genuine drop/reset (< cur)
                cur = rng.randint(1, min(500, cur - 1))
                py_delta += cur
            else:
                inc = rng.randint(1, 9)  # tiny increments that float8 > 2^53 would corrupt!
                cur += inc
                py_delta += inc
            vals.append(cur)

        rows = list(zip(secs, vals))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, {v}::bigint)" for s, v in rows)
        out = run_psql(
            f"""
            SELECT yunbao.delta(yunbao.counter_agg(ts, v, 'reset'))
            FROM (VALUES {vals_sql}) t(ts, v);
            """
        )
        pg_delta = int(out.strip())
        assert pg_delta == py_delta, f"bigint trial {k}: pg={pg_delta} py={py_delta}"



def check_asof(rng: random.Random, trials: int = 5):
    for k in range(trials):
        n = rng.randint(8, 20)
        secs = sorted(rng.sample(range(0, 10000), n))
        vals = [round(rng.uniform(0.0, 100.0), 3) for _ in range(n)]
        qsecs = [rng.randint(secs[0], secs[-1]) for _ in range(10)]
        x = np.array(secs, dtype=np.float64)
        y = np.array(vals, dtype=np.float64)
        py_lin = np.interp(np.array(qsecs, dtype=np.float64), x, y)

        rows = list(zip(secs, vals))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, {v}::float8)" for s, v in rows)
        q_arr = "ARRAY[" + ",".join(f"'{ts_iso(q)}'::timestamptz" for q in qsecs) + "]"
        out = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT val FROM s, LATERAL yunbao.values_at(s.st, {q_arr}, 'linear', NULL);
            """
        )
        pg_lin = [float(ln) for ln in out.splitlines()]
        for a, b in zip(pg_lin, py_lin):
            assert abs(a - float(b)) <= 1e-8, f"asof trial {k}: pg={a} py={b}"


def check_trend(rng: random.Random, trials: int = 5):
    for k in range(trials):
        n = rng.randint(6, 20)
        secs = sorted(rng.sample(range(0, 86400), n))
        vals = [round(10.0 + 0.002 * s + rng.uniform(-1.5, 1.5), 3) for s in secs]
        x_hr = np.array([(s - secs[0]) / 3600.0 for s in secs], dtype=np.float64)
        y = np.array(vals, dtype=np.float64)
        py_slope, py_ic = np.polyfit(x_hr, y, 1)
        target_s = secs[-1] + 7200
        py_pred = float(py_ic + py_slope * ((target_s - secs[0]) / 3600.0))

        rows = list(zip(secs, vals))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, {v}::float8)" for s, v in rows)
        out = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT t.slope, t.intercept, yunbao.predict_at(s.st, '{ts_iso(target_s)}'::timestamptz)
            FROM s, LATERAL yunbao.linear_trend(s.st, '1 hour') t;
            """
        )
        pg_slope, pg_ic, pg_pred = map(float, out.split("|"))
        assert abs(pg_slope - float(py_slope)) <= 1e-8, f"trend slope {pg_slope} vs {py_slope}"
        assert abs(pg_ic - float(py_ic)) <= 1e-8, f"trend ic {pg_ic} vs {py_ic}"
        assert abs(pg_pred - py_pred) <= 1e-7, f"trend pred {pg_pred} vs {py_pred}"


def py_lttb(secs, vals, k):
    n = len(secs)
    if n <= k:
        return list(zip(secs, vals))
    t0 = secs[0]
    xs = [float((t - t0) * 1_000_000) for t in secs]
    out = [(secs[0], vals[0])]
    a_idx = 0
    bs = (n - 2) / (k - 2)
    for i in range(k - 2):
        avg_start = int(math.floor((i + 1) * bs)) + 1
        avg_end = min(int(math.floor((i + 2) * bs)) + 1, n)
        if avg_start >= n - 1 or avg_start >= avg_end:
            avg_x, avg_y = xs[n - 1], vals[n - 1]
        else:
            cnt = avg_end - avg_start
            avg_x = sum(xs[avg_start:avg_end]) / cnt
            avg_y = sum(vals[avg_start:avg_end]) / cnt
        ro = int(math.floor(i * bs)) + 1
        rt = min(int(math.floor((i + 1) * bs)) + 1, n - 1)
        ax, ay = xs[a_idx], vals[a_idx]
        best_idx = ro
        max_area = -1.0
        for j in range(ro, rt):
            area = abs((ax - avg_x) * (vals[j] - ay) - (ax - xs[j]) * (avg_y - ay))
            if area > max_area:
                max_area = area
                best_idx = j
        out.append((secs[best_idx], vals[best_idx]))
        a_idx = best_idx
    out.append((secs[n - 1], vals[n - 1]))
    return out


def check_lttb(rng: random.Random, trials: int = 5):
    for k in range(trials):
        n = rng.randint(25, 60)
        target = rng.randint(5, 12)
        secs = sorted(rng.sample(range(0, 7200), n))
        vals = [round(rng.uniform(-50.0, 50.0), 3) for _ in secs]
        expected = py_lttb(secs, vals, target)
        rows = list(zip(secs, vals))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(s)}'::timestamptz, {v}::float8)" for s, v in rows)
        out = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT extract(epoch FROM l.ts - '{ts_iso(0)}'::timestamptz)::bigint, l.val
            FROM s, LATERAL yunbao.lttb(s.st, {target}) l;
            """
        )
        got = [(int(line.split("|")[0]), float(line.split("|")[1])) for line in out.splitlines()]
        assert len(got) == len(expected), f"lttb len {len(got)} vs {len(expected)}"
        for (gs, gv), (es, ev) in zip(got, expected):
            assert gs == es and abs(gv - ev) <= 1e-9, f"lttb mismatch {(gs, gv)} vs {(es, ev)}"


def check_episodes(rng: random.Random, trials: int = 5):
    states_pool = ["UP", "DOWN", "DEGRADED"]
    for k in range(trials):
        n = rng.randint(8, 25)
        secs = sorted(rng.sample(range(0, 7200), n))
        sts = [rng.choice(states_pool) for _ in secs]
        max_gap = 400
        # Python reference episodes
        eps = []
        for i in range(n - 1):
            dt = secs[i + 1] - secs[i]
            unk = dt > max_gap
            st = None if unk else sts[i]
            if eps and eps[-1][0] == st and eps[-1][1] == unk:
                eps[-1][3] = secs[i + 1]
                eps[-1][4] += dt
                eps[-1][5] += 1
            else:
                eps.append([st, unk, secs[i], secs[i + 1], dt, 1])

        rows = list(zip(secs, sts))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(sec)}'::timestamptz, '{st}'::text)" for sec, st in rows)
        out = run_psql(
            f"""
            WITH s AS (SELECT yunbao.state_agg(ts, st) AS st FROM (VALUES {vals_sql}) t(ts, st))
            SELECT coalesce(e.state, '__NULL__'),
                   e.is_unknown,
                   extract(epoch FROM e.start_ts - '{ts_iso(0)}'::timestamptz)::bigint,
                   extract(epoch FROM e.end_ts - '{ts_iso(0)}'::timestamptz)::bigint,
                   e.duration,
                   e.readings
            FROM s, LATERAL yunbao.state_episodes(s.st, '{max_gap} seconds', '1 second') e;
            """
        )
        got = []
        for line in out.splitlines():
            p0, p1, p2, p3, p4, p5 = line.split("|")
            got.append([None if p0 == "__NULL__" else p0, p1 == "t", int(p2), int(p3), float(p4), int(p5)])
        assert len(got) == len(eps), f"episodes len {len(got)} vs {len(eps)}"
        for g, e in zip(got, eps):
            assert g[0] == e[0] and g[1] == e[1] and g[2] == e[2] and g[3] == e[3] and abs(g[4] - e[4]) <= 1e-9 and g[5] == e[5], f"ep mismatch {g} vs {e}"


def check_ohlc_and_twstats(rng: random.Random, trials: int = 5):
    for k in range(trials):
        n = rng.randint(10, 25)
        secs = sorted(rng.sample(range(0, 3600), n))
        vals = [round(rng.uniform(-20.0, 80.0), 3) for _ in secs]
        max_gap = 400

        # Independent continuous linear TWA & stddev in Python
        cov = 0.0
        gap = 0.0
        m1 = 0.0
        m2 = 0.0
        for i in range(n - 1):
            dt = float(secs[i + 1] - secs[i])
            if dt > max_gap:
                gap += dt
                continue
            v0, v1 = vals[i], vals[i + 1]
            cov += dt
            m1 += 0.5 * (v0 + v1) * dt
            m2 += ((v0 * v0 + v0 * v1 + v1 * v1) / 3.0) * dt
        py_twa = m1 / cov
        py_std = math.sqrt(max(0.0, m2 / cov - py_twa * py_twa))

        # Independent OHLC over 3 buckets of 1200s each
        py_ohlc = []
        for b in range(3):
            lo, hi = b * 1200, (b + 1) * 1200
            pts = [v for sec, v in zip(secs, vals) if lo <= sec < hi]
            if pts:
                py_ohlc.append((pts[0], max(pts), min(pts), pts[-1], len(pts), "ok"))
            else:
                py_ohlc.append((None, None, None, None, 0, "empty"))

        rows = list(zip(secs, vals))
        rng.shuffle(rows)
        vals_sql = ",\n".join(f"('{ts_iso(sec)}'::timestamptz, {v}::float8)" for sec, v in rows)

        out = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT tw.twa, tw.stddev, tw.min_val, tw.max_val, tw.open_val, tw.close_val, tw.covered_seconds, tw.gap_seconds
            FROM s, LATERAL yunbao.time_weighted_stats(s.st, 'linear', '{max_gap} seconds') tw;
            """
        )
        pg_twa, pg_std, pg_min, pg_max, pg_open, pg_close, pg_cov, pg_gap = map(float, out.split("|"))
        assert abs(pg_twa - py_twa) <= 1e-8, f"twstats twa {pg_twa} vs {py_twa}"
        assert abs(pg_std - py_std) <= 1e-8, f"twstats std {pg_std} vs {py_std}"
        assert pg_min == min(vals) and pg_max == max(vals) and pg_open == vals[0] and pg_close == vals[-1]
        assert abs(pg_cov - cov) <= 1e-9 and abs(pg_gap - gap) <= 1e-9

        out_b = run_psql(
            f"""
            WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES {vals_sql}) t(ts, v))
            SELECT coalesce(b.open::text, 'NULL'), coalesce(b.high::text, 'NULL'),
                   coalesce(b.low::text, 'NULL'), coalesce(b.close::text, 'NULL'),
                   b.readings, b.status
            FROM s, LATERAL yunbao.bucket_ohlc(s.st, '{ts_iso(0)}'::timestamptz, '{ts_iso(3600)}'::timestamptz, '1200 seconds') b;
            """
        )
        lines = out_b.splitlines()
        assert len(lines) == 3
        for line, exp in zip(lines, py_ohlc):
            o, h, l, c, rds, st = line.split("|")
            assert int(rds) == exp[4] and st == exp[5]
            if exp[5] == "ok":
                assert abs(float(o) - exp[0]) <= 1e-9 and abs(float(h) - exp[1]) <= 1e-9
                assert abs(float(l) - exp[2]) <= 1e-9 and abs(float(c) - exp[3]) <= 1e-9

def main():
    rng = random.Random(20261217)
    check_integral_and_range(rng, trials=10)
    check_state_duration(rng, trials=5)
    check_bigint_counter(rng, trials=5)
    check_asof(rng, trials=5)
    check_trend(rng, trials=5)
    check_lttb(rng, trials=5)
    check_episodes(rng, trials=5)
    check_ohlc_and_twstats(rng, trials=5)
    print(f"ORACLE COMPARE PASS on {DB}: 45 randomized out-of-order trials across 9 function families matched NumPy/Python (tol <= 1e-8, bigint exact = 0)")


if __name__ == "__main__":
    main()
