//! state_agg / state_duration / bucket_state_duration:
//! discrete state duration accounting with honest unknown_seconds on gaps > max_gap.
use crate::points::{agg_context, error_hint, interval_us, ts_us, us_ts};
use pgrx::prelude::*;
use pgrx::{Internal, PgMemoryContexts};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

#[allow(non_camel_case_types)]
#[derive(PostgresType, Serialize, Deserialize, Clone, Debug)]
pub struct state_state {
    pub v: u32,
    pub ts: Vec<i64>,
    pub states: Vec<String>,
}

#[derive(Default, Clone, Serialize, Deserialize)]
struct StateAcc {
    pts: Vec<(i64, String)>,
}

pub fn validate_state(s: &state_state) {
    if s.v != 1 {
        error!("yunbao: unsupported state_state version {}", s.v);
    }
    if s.ts.is_empty() || s.ts.len() != s.states.len() || s.ts.windows(2).any(|w| w[0] >= w[1]) {
        error!("yunbao: invalid state_state (ts must be strictly increasing and match states)");
    }
}

fn parse_opt_max_gap(max_gap: Option<Interval>) -> Option<i64> {
    max_gap.map(|iv| {
        let g = interval_us(&iv, "max_gap");
        if g <= 0 {
            error_hint(
                "yunbao: max_gap must be > 0".to_string(),
                "Pass a positive interval for max_gap (or NULL to disable gap skipping).",
            );
        }
        g
    })
}

fn parse_unit(unit: Option<Interval>) -> i64 {
    let iv = unit.unwrap_or_else(|| Interval::from_seconds(1.0));
    let u = interval_us(&iv, "unit");
    if u <= 0 {
        error_hint(
            "yunbao: unit must be > 0".to_string(),
            "Pass a positive interval for unit, such as '1 second', '1 minute', or '1 hour'.",
        );
    }
    u
}

#[pg_extern(immutable, parallel_safe)]
fn yb_state_trans(
    state: Option<Internal>,
    ts: Option<TimestampWithTimeZone>,
    val: Option<&str>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    unsafe {
        let ctx = agg_context(fcinfo, "yb_state_trans");
        let mut st = state.unwrap_or_default();
        let (Some(ts), Some(val)) = (ts, val) else {
            return st;
        };
        let t = ts_us(ts);
        let mut mc = PgMemoryContexts::For(ctx);
        mc.switch_to(|_| {
            if let Some(acc) = st.get_mut::<StateAcc>() {
                acc.pts.push((t, val.to_string()));
            } else {
                let mut acc = StateAcc::default();
                acc.pts.push((t, val.to_string()));
                st.insert(acc);
            }
        });
        st
    }
}

#[pg_extern(immutable, parallel_safe)]
fn yb_state_combine(a: Option<Internal>, b: Option<Internal>, fcinfo: pg_sys::FunctionCallInfo) -> Internal {
    unsafe {
        let ctx = agg_context(fcinfo, "yb_state_combine");
        let mut a = a.unwrap_or_default();
        let b = b.unwrap_or_default();
        let bs = match b.get::<StateAcc>() {
            Some(bs) => bs.clone(),
            None => return a,
        };
        let mut mc = PgMemoryContexts::For(ctx);
        mc.switch_to(|_| {
            if let Some(acc) = a.get_mut::<StateAcc>() {
                acc.pts.extend(bs.pts);
            } else {
                a.insert(bs);
            }
        });
        a
    }
}

#[pg_extern(immutable, parallel_safe, strict)]
fn yb_state_serial(state: Internal) -> Vec<u8> {
    let s = unsafe { state.get::<StateAcc>() }.cloned().unwrap_or_default();
    serde_json::to_vec(&s).unwrap_or_else(|e| error!("yunbao: state_state serialize failed: {}", e))
}

#[pg_extern(immutable, parallel_safe, strict)]
fn yb_state_deserial(bytes: &[u8], _dummy: Internal) -> Internal {
    let acc: StateAcc = serde_json::from_slice(bytes)
        .unwrap_or_else(|e| error!("yunbao: state_state deserialize failed: {}", e));
    Internal::new(acc)
}

#[pg_extern(immutable, parallel_safe)]
fn yb_state_final(state: Option<Internal>) -> Option<state_state> {
    let st = state?;
    let acc = unsafe { st.get::<StateAcc>() }?;
    if acc.pts.is_empty() {
        return None;
    }
    let mut v = acc.pts.clone();
    v.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.cmp(&b.1)));
    let mut ts = Vec::with_capacity(v.len());
    let mut states = Vec::with_capacity(v.len());
    for (t, s) in v {
        if let Some(&last_t) = ts.last() {
            if last_t == t {
                if states.last().map(|x: &String| x.as_str()) == Some(s.as_str()) {
                    continue;
                }
                error_hint(
                    format!(
                        "yunbao: duplicate timestamp {} with different states ('{}' vs '{}')",
                        us_ts(t).to_iso_string_with_timezone("UTC").unwrap_or_default(),
                        states.last().unwrap(),
                        s
                    ),
                    "Deduplicate conflicting state records at the same timestamp before calling state_agg.",
                );
            }
        }
        ts.push(t);
        states.push(s);
    }
    Some(state_state { v: 1, ts, states })
}

/// Duration spent in each discrete state, with segments > max_gap reported as is_unknown = true.
#[pg_extern(immutable, parallel_safe)]
fn state_duration(
    s: Option<state_state>,
    max_gap: default!(Option<Interval>, "NULL"),
    unit: default!(Option<Interval>, "'1 second'"),
) -> TableIterator<
    'static,
    (
        name!(state, Option<String>),
        name!(is_unknown, bool),
        name!(duration, f64),
        name!(pct, f64),
        name!(segments, i64),
    ),
> {
    let mut rows: Vec<(Option<String>, bool, f64, f64, i64)> = Vec::new();
    let Some(s) = s else {
        return TableIterator::new(rows);
    };
    validate_state(&s);
    let gap = parse_opt_max_gap(max_gap);
    let unit_us = parse_unit(unit);
    if s.ts.len() < 2 {
        return TableIterator::new(rows);
    }

    let mut by_state: BTreeMap<String, (i64, i64)> = BTreeMap::new();
    let mut unk_us: i64 = 0;
    let mut unk_segs: i64 = 0;
    let mut total_us: i64 = 0;

    for i in 0..(s.ts.len() - 1) {
        let dt = s.ts[i + 1] - s.ts[i];
        if dt <= 0 {
            continue;
        }
        total_us += dt;
        if gap.map_or(false, |g| dt > g) {
            unk_us += dt;
            unk_segs += 1;
        } else {
            let entry = by_state.entry(s.states[i].clone()).or_insert((0, 0));
            entry.0 += dt;
            entry.1 += 1;
        }
    }

    if total_us == 0 {
        return TableIterator::new(rows);
    }
    let total_f = total_us as f64;
    let unit_f = unit_us as f64;
    for (st_name, (dur_us, segs)) in by_state {
        rows.push((Some(st_name), false, (dur_us as f64) / unit_f, (dur_us as f64) / total_f, segs));
    }
    if unk_us > 0 {
        rows.push((None, true, (unk_us as f64) / unit_f, (unk_us as f64) / total_f, unk_segs));
    }
    TableIterator::new(rows)
}

/// Per-bucket discrete state duration on the fixed grid [start, stop) with step width.
#[pg_extern(immutable, parallel_safe)]
fn bucket_state_duration(
    s: Option<state_state>,
    start: Option<TimestampWithTimeZone>,
    stop: Option<TimestampWithTimeZone>,
    width: Option<Interval>,
    max_gap: default!(Option<Interval>, "NULL"),
    unit: default!(Option<Interval>, "'1 second'"),
) -> TableIterator<
    'static,
    (
        name!(bucket_start, TimestampWithTimeZone),
        name!(bucket_end, TimestampWithTimeZone),
        name!(state, Option<String>),
        name!(is_unknown, bool),
        name!(duration, Option<f64>),
        name!(covered_seconds, f64),
        name!(unknown_seconds, f64),
        name!(readings, i64),
        name!(status, String),
    ),
> {
    let mut rows: Vec<(
        TimestampWithTimeZone,
        TimestampWithTimeZone,
        Option<String>,
        bool,
        Option<f64>,
        f64,
        f64,
        i64,
        String,
    )> = Vec::new();
    let (Some(s), Some(start), Some(stop), Some(width)) = (s, start, stop, width) else {
        return TableIterator::new(rows);
    };
    validate_state(&s);
    let gap = parse_opt_max_gap(max_gap);
    let unit_us = parse_unit(unit);
    let w = interval_us(&width, "width");
    if w <= 0 {
        error_hint(
            "yunbao: width must be > 0".to_string(),
            "Pass a positive interval for width, such as '15 minutes' or '1 hour'.",
        );
    }
    let (a0, b0) = (ts_us(start), ts_us(stop));
    if b0 > a0 && (b0 - a0) / w > 10_000_000 {
        error!("yunbao: bucket_state_duration grid would exceed 10,000,000 buckets");
    }

    let unit_f = unit_us as f64;
    let mut t = a0;
    while t < b0 {
        let e = match t.checked_add(w) {
            Some(e) => e,
            None => break,
        };
        let readings = (s.ts.partition_point(|&x| x < e) - s.ts.partition_point(|&x| x < t)) as i64;
        let mut by_state: BTreeMap<String, i64> = BTreeMap::new();
        let mut covered_us: i64 = 0;
        let mut unknown_us: i64 = 0;

        if s.ts.len() >= 2 {
            let first = s.ts.partition_point(|&x| x <= t).saturating_sub(1);
            for i in first..(s.ts.len() - 1) {
                let t0 = s.ts[i];
                let t1 = s.ts[i + 1];
                if t0 >= e {
                    break;
                }
                if t1 <= t {
                    continue;
                }
                let ov0 = t0.max(t);
                let ov1 = t1.min(e);
                let ov = ov1 - ov0;
                if ov <= 0 {
                    continue;
                }
                let dt = t1 - t0;
                if gap.map_or(false, |g| dt > g) {
                    unknown_us += ov;
                } else {
                    covered_us += ov;
                    *by_state.entry(s.states[i].clone()).or_insert(0) += ov;
                }
            }
        }

        let cov_s = (covered_us as f64) / 1_000_000.0;
        let unk_s = (unknown_us as f64) / 1_000_000.0;
        let status = if covered_us == 0 && unknown_us == 0 {
            "no_data"
        } else if unknown_us > 0 {
            "gap"
        } else if covered_us < (e - t) {
            "partial"
        } else {
            "ok"
        };

        if by_state.is_empty() && unknown_us == 0 {
            rows.push((us_ts(t), us_ts(e), None, true, None, 0.0, 0.0, readings, status.to_string()));
        } else {
            for (st_name, dur_us) in by_state {
                rows.push((
                    us_ts(t),
                    us_ts(e),
                    Some(st_name),
                    false,
                    Some((dur_us as f64) / unit_f),
                    cov_s,
                    unk_s,
                    readings,
                    status.to_string(),
                ));
            }
            if unknown_us > 0 {
                rows.push((
                    us_ts(t),
                    us_ts(e),
                    None,
                    true,
                    Some((unknown_us as f64) / unit_f),
                    cov_s,
                    unk_s,
                    readings,
                    status.to_string(),
                ));
            }
        }
        t = e;
    }
    TableIterator::new(rows)
}

/// Build a state_state directly from parallel (ts[], state[]) arrays without unnest + re-aggregate.
#[pg_extern(immutable, parallel_safe)]
fn state_from_arrays(
    ts: Option<pgrx::Array<TimestampWithTimeZone>>,
    states: Option<pgrx::Array<&str>>,
) -> Option<state_state> {
    let (ts, states) = (ts?, states?);
    if ts.len() != states.len() {
        error_hint(
            format!("yunbao: state_from_arrays array length mismatch ({} vs {})", ts.len(), states.len()),
            "Ensure ts[] and state[] have identical length (e.g. from aligned array_agg calls).",
        );
    }
    let mut v: Vec<(i64, String)> = Vec::with_capacity(ts.len());
    for (t_opt, s_opt) in ts.iter().zip(states.iter()) {
        if let (Some(t), Some(s)) = (t_opt, s_opt) {
            v.push((ts_us(t), s.to_string()));
        }
    }
    if v.is_empty() {
        return None;
    }
    v.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.cmp(&b.1)));
    let mut out_ts = Vec::with_capacity(v.len());
    let mut out_st = Vec::with_capacity(v.len());
    for (t, s) in v {
        if let Some(&last_t) = out_ts.last() {
            if last_t == t {
                if out_st.last().map(|x: &String| x.as_str()) == Some(s.as_str()) {
                    continue;
                }
                error_hint(
                    format!(
                        "yunbao: duplicate timestamp {} with different states ('{}' vs '{}')",
                        us_ts(t).to_iso_string_with_timezone("UTC").unwrap_or_default(),
                        out_st.last().unwrap(),
                        s
                    ),
                    "Deduplicate conflicting state records at the same timestamp before calling state_from_arrays.",
                );
            }
        }
        out_ts.push(t);
        out_st.push(s);
    }
    Some(state_state { v: 1, ts: out_ts, states: out_st })
}

/// ASOF point-in-time discrete state lookup on state_state, returning NULL if stale (> max_gap).
#[pg_extern(immutable, parallel_safe)]
fn state_at(
    s: Option<state_state>,
    at: Option<TimestampWithTimeZone>,
    max_gap: default!(Option<Interval>, "NULL"),
) -> Option<String> {
    let (s, at) = (s?, at?);
    validate_state(&s);
    let gap = parse_opt_max_gap(max_gap);
    let t = ts_us(at);
    let j = s.ts.partition_point(|&x| x <= t);
    if j == 0 {
        return None;
    }
    let p = j - 1;
    if gap.map_or(true, |g| t - s.ts[p] <= g) {
        Some(s.states[p].clone())
    } else {
        None
    }
}

// ---------------------------------------------------------------------------
// Contiguous state episodes / gaps-and-islands on state_state (0.4.0-dev)
// ---------------------------------------------------------------------------

/// Merge contiguous segments of the same state into episodes (splits on state change or max_gap).
#[pg_extern(immutable, parallel_safe)]
fn state_episodes(
    s: Option<state_state>,
    max_gap: default!(Option<Interval>, "NULL"),
    unit: default!(Option<Interval>, "'1 second'"),
) -> TableIterator<
    'static,
    (
        name!(state, Option<String>),
        name!(is_unknown, bool),
        name!(start_ts, TimestampWithTimeZone),
        name!(end_ts, TimestampWithTimeZone),
        name!(duration, f64),
        name!(readings, i64),
    ),
> {
    let mut rows: Vec<(Option<String>, bool, TimestampWithTimeZone, TimestampWithTimeZone, f64, i64)> =
        Vec::new();
    let Some(s) = s else {
        return TableIterator::new(rows);
    };
    validate_state(&s);
    if s.ts.len() < 2 {
        return TableIterator::new(rows);
    }
    let gap_us = parse_opt_max_gap(max_gap);
    let unit_us = parse_unit(unit);

    // (state_opt, is_unknown, start_us, end_us, dur_us, readings)
    let mut ep: Option<(Option<String>, bool, i64, i64, i128, i64)> = None;

    for i in 0..(s.ts.len() - 1) {
        let t0 = s.ts[i];
        let t1 = s.ts[i + 1];
        let dt = t1 - t0;
        if dt <= 0 {
            continue;
        }
        let is_unk = gap_us.is_some_and(|g| dt > g);
        let st_opt = if is_unk { None } else { Some(s.states[i].clone()) };

        match ep.as_mut() {
            Some(cur) if cur.1 == is_unk && cur.0 == st_opt => {
                cur.3 = t1;
                cur.4 += dt as i128;
                cur.5 += 1;
            }
            _ => {
                if let Some((st, unk, st_us, en_us, dur_us, rds)) = ep.take() {
                    rows.push((st, unk, us_ts(st_us), us_ts(en_us), (dur_us as f64) / (unit_us as f64), rds));
                }
                ep = Some((st_opt, is_unk, t0, t1, dt as i128, 1));
            }
        }
    }

    if let Some((st, unk, st_us, en_us, dur_us, rds)) = ep.take() {
        rows.push((st, unk, us_ts(st_us), us_ts(en_us), (dur_us as f64) / (unit_us as f64), rds));
    }

    TableIterator::new(rows)
}
