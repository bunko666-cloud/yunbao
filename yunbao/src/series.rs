//! series_agg + resample: fixed time-grid resampling with LOCF or linear interpolation
//! and staleness -> NULL. See DESIGN.md 8.3.
use crate::points::*;
use pgrx::prelude::*;
use pgrx::Internal;
use serde::{Deserialize, Serialize};

#[allow(non_camel_case_types)]
#[derive(PostgresType, Serialize, Deserialize, Clone, Debug)]
pub struct series_state {
    pub v: u32,
    pub ts: Vec<i64>,
    pub vals: Vec<f64>,
}

#[pg_extern(immutable, parallel_safe)]
fn yb_series_final(state: Option<Internal>) -> Option<series_state> {
    let st = state?;
    let s = unsafe { st.get::<PointsState>() }?;
    let sd = sort_dedup(&s.pts, true);
    if sd.pts.is_empty() {
        return None;
    }
    Some(series_state { v: 1, ts: sd.pts.iter().map(|p| p.ts).collect(), vals: sd.pts.iter().map(|p| p.v).collect() })
}

pub fn resample_core(ts: &[i64], vals: &[f64], start: i64, stop: i64, step: i64, linear: bool, stale: Option<i64>) -> Vec<(i64, Option<f64>)> {
    let mut out = Vec::new();
    let mut j: usize = 0; // number of points with ts <= t
    let mut t = start;
    while t < stop {
        while j < ts.len() && ts[j] <= t {
            j += 1;
        }
        let val = if j == 0 {
            None
        } else {
            let p = j - 1;
            if ts[p] == t {
                Some(vals[p])
            } else if !linear {
                if stale.map_or(true, |s| t - ts[p] <= s) { Some(vals[p]) } else { None }
            } else if j < ts.len() {
                let span = ts[j] - ts[p];
                if stale.map_or(true, |s| span <= s) {
                    let f = (t - ts[p]) as f64 / span as f64;
                    Some(vals[p] + (vals[j] - vals[p]) * f)
                } else {
                    None
                }
            } else {
                None
            }
        };
        out.push((t, val));
        t = match t.checked_add(step) {
            Some(n) => n,
            None => break,
        };
    }
    out
}

#[pg_extern(immutable, parallel_safe)]
fn resample(
    s: Option<series_state>,
    start: Option<TimestampWithTimeZone>,
    stop: Option<TimestampWithTimeZone>,
    step: Option<Interval>,
    method: Option<&str>,
    max_stale: Option<Interval>,
) -> TableIterator<'static, (name!(ts, TimestampWithTimeZone), name!(value, Option<f64>))> {
    let empty: Vec<(TimestampWithTimeZone, Option<f64>)> = Vec::new();
    let (Some(s), Some(start), Some(stop), Some(step), Some(method)) = (s, start, stop, step, method) else {
        return TableIterator::new(empty);
    };
    if s.v != 1 {
        error!("yunbao: unsupported series_state version {}", s.v);
    }
    if s.ts.len() != s.vals.len() || s.ts.windows(2).any(|w| w[0] >= w[1]) {
        error!("yunbao: invalid series_state (ts must be strictly increasing and match vals)");
    }
    let linear = match method.trim().to_ascii_lowercase().as_str() {
        "locf" => false,
        "linear" => true,
        other => crate::points::error_hint(
            format!("yunbao: unknown resample method \"{other}\" (expected 'locf' or 'linear')"),
            "Use method 'locf' or 'linear'.",
        ),
    };
    let step_us = interval_us(&step, "step");
    if step_us <= 0 {
        error!("yunbao: step must be > 0");
    }
    let stale = max_stale.map(|i| {
        let u = interval_us(&i, "max_stale");
        if u < 0 {
            error!("yunbao: max_stale must be >= 0");
        }
        u
    });
    let (a, b) = (ts_us(start), ts_us(stop));
    if b > a && (b - a) / step_us > 10_000_000 {
        error!("yunbao: resample grid would exceed 10,000,000 points");
    }
    let rows: Vec<(TimestampWithTimeZone, Option<f64>)> =
        resample_core(&s.ts, &s.vals, a, b, step_us, linear, stale).into_iter().map(|(t, v)| (us_ts(t), v)).collect();
    TableIterator::new(rows)
}
