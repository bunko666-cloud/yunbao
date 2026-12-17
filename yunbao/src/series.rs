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

// ---------------------------------------------------------------------------
// v0.4.0-dev: integral, time_weighted_avg, bucket_integral
// ---------------------------------------------------------------------------

fn validate_series(s: &series_state) {
    if s.v != 1 {
        error!("yunbao: unsupported series_state version {}", s.v);
    }
    if s.ts.len() != s.vals.len() || s.ts.windows(2).any(|w| w[0] >= w[1]) {
        error!("yunbao: invalid series_state (ts must be strictly increasing and match vals)");
    }
}

fn parse_integral_method(method: &str) -> bool {
    match method.trim().to_ascii_lowercase().as_str() {
        "linear" => true,
        "locf" => false,
        other => crate::points::error_hint(
            format!("yunbao: unknown integral method \"{other}\" (expected 'linear' or 'locf')"),
            "Use method 'linear' or 'locf'.",
        ),
    }
}

fn parse_integral_max_gap(max_gap: Option<Interval>) -> Option<i64> {
    max_gap.map(|iv| {
        let u = interval_us(&iv, "max_gap");
        if u < 0 {
            crate::points::error_hint(
                "yunbao: max_gap must be >= 0".to_string(),
                "Pass a non-negative interval for max_gap, or NULL for no limit.",
            );
        }
        u
    })
}

fn parse_integral_unit(unit: &Interval) -> i64 {
    let u = interval_us(unit, "unit");
    if u <= 0 {
        crate::points::error_hint(
            "yunbao: unit must be > 0".to_string(),
            "Pass a positive interval for unit, such as '1 second' or '1 hour'.",
        );
    }
    u
}

/// Integrate (ts, vals) over all segments with dt <= max_gap.
/// Returns (area_in_value_times_us, covered_us).
pub fn integral_core(ts: &[i64], vals: &[f64], linear: bool, max_gap: Option<i64>) -> (f64, i64) {
    if ts.len() < 2 {
        return (0.0, 0);
    }
    let mut area_us = 0.0_f64;
    let mut covered_us: i64 = 0;
    for i in 0..(ts.len() - 1) {
        let dt = ts[i + 1] - ts[i];
        if max_gap.map_or(false, |g| dt > g) {
            continue;
        }
        let avg = if linear { 0.5 * (vals[i] + vals[i + 1]) } else { vals[i] };
        area_us += avg * (dt as f64);
        covered_us += dt;
    }
    (area_us, covered_us)
}

#[derive(Debug, Clone)]
pub struct BucketIntegralRow {
    pub start: i64,
    pub end: i64,
    pub integral: Option<f64>,
    pub covered_s: f64,
    pub gap_s: f64,
    pub readings: i64,
    pub status: &'static str,
}

pub fn eval_bucket_integral(
    ts: &[i64],
    vals: &[f64],
    b0: i64,
    b1: i64,
    linear: bool,
    max_gap: Option<i64>,
    unit_us: i64,
) -> BucketIntegralRow {
    let lo_idx = ts.partition_point(|&t| t < b0);
    let hi_idx = ts.partition_point(|&t| t < b1);
    let readings = (hi_idx - lo_idx) as i64;

    let mut area_us = 0.0_f64;
    let mut covered_us: i64 = 0;
    let mut gap_us: i64 = 0;

    if ts.len() >= 2 {
        // First segment i with ts[i+1] > b0
        let first_seg = ts.partition_point(|&t| t <= b0).saturating_sub(1);
        for i in first_seg..(ts.len() - 1) {
            let t0 = ts[i];
            let t1 = ts[i + 1];
            if t0 >= b1 {
                break;
            }
            if t1 <= b0 {
                continue;
            }
            let ov0 = t0.max(b0);
            let ov1 = t1.min(b1);
            let ov = ov1 - ov0;
            if ov <= 0 {
                continue;
            }
            let dt = t1 - t0;
            if max_gap.map_or(false, |g| dt > g) {
                gap_us += ov;
                continue;
            }
            covered_us += ov;
            if linear {
                let dv = vals[i + 1] - vals[i];
                let dtf = dt as f64;
                let v0 = vals[i] + dv * ((ov0 - t0) as f64 / dtf);
                let v1 = vals[i] + dv * ((ov1 - t0) as f64 / dtf);
                area_us += 0.5 * (v0 + v1) * (ov as f64);
            } else {
                area_us += vals[i] * (ov as f64);
            }
        }
    }

    let integral = if covered_us == 0 { None } else { Some(area_us / (unit_us as f64)) };
    let status = if covered_us == 0 {
        "no_data"
    } else if gap_us > 0 {
        "gap"
    } else if covered_us < (b1 - b0) {
        "partial"
    } else {
        "ok"
    };

    BucketIntegralRow {
        start: b0,
        end: b1,
        integral,
        covered_s: (covered_us as f64) / 1_000_000.0,
        gap_s: (gap_us as f64) / 1_000_000.0,
        readings,
        status,
    }
}

/// Time integral of a gauge series_state, skipping segments longer than max_gap.
#[pg_extern(immutable, parallel_safe)]
fn integral(
    s: Option<series_state>,
    method: default!(Option<&str>, "'linear'"),
    max_gap: default!(Option<Interval>, "NULL"),
    unit: default!(Option<Interval>, "'1 second'"),
) -> Option<f64> {
    let s = s?;
    validate_series(&s);
    let linear = parse_integral_method(method.unwrap_or("linear"));
    let gap = parse_integral_max_gap(max_gap);
    let unit_iv = unit.unwrap_or_else(|| Interval::from_seconds(1.0));
    let unit_us = parse_integral_unit(&unit_iv);
    let (area_us, covered_us) = integral_core(&s.ts, &s.vals, linear, gap);
    if covered_us == 0 {
        None
    } else {
        Some(area_us / (unit_us as f64))
    }
}

/// Time-weighted average of a gauge series_state over valid (non-gap) segments.
#[pg_extern(immutable, parallel_safe)]
fn time_weighted_avg(
    s: Option<series_state>,
    method: default!(Option<&str>, "'linear'"),
    max_gap: default!(Option<Interval>, "NULL"),
) -> Option<f64> {
    let s = s?;
    validate_series(&s);
    let linear = parse_integral_method(method.unwrap_or("linear"));
    let gap = parse_integral_max_gap(max_gap);
    let (area_us, covered_us) = integral_core(&s.ts, &s.vals, linear, gap);
    if covered_us == 0 {
        None
    } else {
        Some(area_us / (covered_us as f64))
    }
}

/// Per-bucket time integral on the fixed grid [start, stop) with step width.
#[pg_extern(immutable, parallel_safe)]
fn bucket_integral(
    s: Option<series_state>,
    start: Option<TimestampWithTimeZone>,
    stop: Option<TimestampWithTimeZone>,
    width: Option<Interval>,
    method: default!(Option<&str>, "'linear'"),
    max_gap: default!(Option<Interval>, "NULL"),
    unit: default!(Option<Interval>, "'1 second'"),
) -> TableIterator<
    'static,
    (
        name!(bucket_start, TimestampWithTimeZone),
        name!(bucket_end, TimestampWithTimeZone),
        name!(integral, Option<f64>),
        name!(covered_seconds, f64),
        name!(gap_seconds, f64),
        name!(readings, i64),
        name!(status, String),
    ),
> {
    let empty: Vec<(TimestampWithTimeZone, TimestampWithTimeZone, Option<f64>, f64, f64, i64, String)> = Vec::new();
    let (Some(s), Some(start), Some(stop), Some(width)) = (s, start, stop, width) else {
        return TableIterator::new(empty);
    };
    validate_series(&s);
    let linear = parse_integral_method(method.unwrap_or("linear"));
    let gap = parse_integral_max_gap(max_gap);
    let unit_iv = unit.unwrap_or_else(|| Interval::from_seconds(1.0));
    let unit_us = parse_integral_unit(&unit_iv);
    let w = interval_us(&width, "width");
    if w <= 0 {
        crate::points::error_hint(
            "yunbao: width must be > 0".to_string(),
            "Pass a positive interval for width, such as '15 minutes' or '1 hour'.",
        );
    }
    let (a0, b0) = (ts_us(start), ts_us(stop));
    if b0 > a0 && (b0 - a0) / w > 10_000_000 {
        error!("yunbao: bucket_integral grid would exceed 10,000,000 buckets");
    }
    let mut rows = Vec::new();
    let mut t = a0;
    while t < b0 {
        let e = match t.checked_add(w) {
            Some(e) => e,
            None => break,
        };
        let b = eval_bucket_integral(&s.ts, &s.vals, t, e, linear, gap, unit_us);
        rows.push((us_ts(b.start), us_ts(b.end), b.integral, b.covered_s, b.gap_s, b.readings, b.status.to_string()));
        t = e;
    }
    TableIterator::new(rows)
}

// ---------------------------------------------------------------------------
// Threshold / range duration on series_state (0.4.0-dev)
// ---------------------------------------------------------------------------

fn validate_range_bounds(lower: Option<f64>, upper: Option<f64>) {
    if lower.is_none() && upper.is_none() {
        crate::points::error_hint(
            "yunbao: time_in_range requires at least one of lower or upper".to_string(),
            "Pass lower (v >= lower), upper (v <= upper), or both (lower <= v <= upper).",
        );
    }
    if let Some(l) = lower {
        if !l.is_finite() {
            crate::points::error_hint(
                "yunbao: lower bound must be finite".to_string(),
                "Pass a finite float8 value or NULL for lower.",
            );
        }
    }
    if let Some(u) = upper {
        if !u.is_finite() {
            crate::points::error_hint(
                "yunbao: upper bound must be finite".to_string(),
                "Pass a finite float8 value or NULL for upper.",
            );
        }
    }
    if let (Some(l), Some(u)) = (lower, upper) {
        if l > u {
            crate::points::error_hint(
                format!("yunbao: lower ({}) must be <= upper ({})", l, u),
                "Swap lower and upper so that lower <= upper.",
            );
        }
    }
}

#[inline]
fn val_in_range(v: f64, lower: Option<f64>, upper: Option<f64>) -> bool {
    if let Some(l) = lower {
        if v < l {
            return false;
        }
    }
    if let Some(u) = upper {
        if v > u {
            return false;
        }
    }
    true
}

/// Fraction of segment [v0 -> v1] spent inside [lower, upper].
#[inline]
fn segment_in_range_frac(v0: f64, v1: f64, lower: Option<f64>, upper: Option<f64>, linear: bool) -> f64 {
    if !linear || (v1 - v0).abs() == 0.0 {
        return if val_in_range(v0, lower, upper) { 1.0 } else { 0.0 };
    }
    let (lo_v, hi_v) = if v0 < v1 { (v0, v1) } else { (v1, v0) };
    let dv = hi_v - lo_v;
    let u_a = match lower {
        Some(l) => ((l - lo_v) / dv).max(0.0),
        None => 0.0,
    };
    let u_b = match upper {
        Some(u) => ((u - lo_v) / dv).min(1.0),
        None => 1.0,
    };
    (u_b - u_a).max(0.0)
}

fn time_in_range_core(
    ts: &[i64],
    vals: &[f64],
    lower: Option<f64>,
    upper: Option<f64>,
    linear: bool,
    max_gap: Option<i64>,
) -> (f64, i64) {
    if ts.len() < 2 {
        return (0.0, 0);
    }
    let mut in_us = 0.0_f64;
    let mut covered_us: i64 = 0;
    for i in 0..(ts.len() - 1) {
        let dt = ts[i + 1] - ts[i];
        if dt <= 0 {
            continue;
        }
        if max_gap.map_or(false, |g| dt > g) {
            continue;
        }
        covered_us += dt;
        let frac = segment_in_range_frac(vals[i], vals[i + 1], lower, upper, linear);
        in_us += frac * (dt as f64);
    }
    (in_us, covered_us)
}

fn eval_bucket_time_in_range(
    ts: &[i64],
    vals: &[f64],
    b0: i64,
    b1: i64,
    lower: Option<f64>,
    upper: Option<f64>,
    linear: bool,
    max_gap: Option<i64>,
    unit_us: i64,
) -> (Option<f64>, f64, f64, i64, &'static str) {
    let readings = (ts.partition_point(|&t| t < b1) - ts.partition_point(|&t| t < b0)) as i64;
    let mut in_us = 0.0_f64;
    let mut covered_us: i64 = 0;
    let mut gap_us: i64 = 0;

    if ts.len() >= 2 {
        let start_idx = ts.partition_point(|&t| t <= b0).saturating_sub(1);
        for i in start_idx..(ts.len() - 1) {
            let t0 = ts[i];
            let t1 = ts[i + 1];
            if t0 >= b1 {
                break;
            }
            if t1 <= b0 {
                continue;
            }
            let ov0 = t0.max(b0);
            let ov1 = t1.min(b1);
            let ov = ov1 - ov0;
            if ov <= 0 {
                continue;
            }
            let dt = t1 - t0;
            if max_gap.map_or(false, |g| dt > g) {
                gap_us += ov;
                continue;
            }
            covered_us += ov;
            let frac = if linear {
                let dv = vals[i + 1] - vals[i];
                let dtf = dt as f64;
                let va = vals[i] + dv * ((ov0 - t0) as f64 / dtf);
                let vb = vals[i] + dv * ((ov1 - t0) as f64 / dtf);
                segment_in_range_frac(va, vb, lower, upper, true)
            } else {
                segment_in_range_frac(vals[i], vals[i + 1], lower, upper, false)
            };
            in_us += frac * (ov as f64);
        }
    }

    let duration = if covered_us == 0 { None } else { Some(in_us / (unit_us as f64)) };
    let status = if covered_us == 0 {
        "no_data"
    } else if gap_us > 0 {
        "gap"
    } else if covered_us < (b1 - b0) {
        "partial"
    } else {
        "ok"
    };
    (duration, (covered_us as f64) / 1_000_000.0, (gap_us as f64) / 1_000_000.0, readings, status)
}

/// Duration a gauge series_state spends inside [lower, upper], skipping gaps > max_gap.
#[pg_extern(immutable, parallel_safe)]
fn time_in_range(
    s: Option<series_state>,
    lower: default!(Option<f64>, "NULL"),
    upper: default!(Option<f64>, "NULL"),
    method: default!(Option<&str>, "'linear'"),
    max_gap: default!(Option<Interval>, "NULL"),
    unit: default!(Option<Interval>, "'1 second'"),
) -> Option<f64> {
    validate_range_bounds(lower, upper);
    let s = s?;
    validate_series(&s);
    let linear = parse_integral_method(method.unwrap_or("linear"));
    let gap = parse_integral_max_gap(max_gap);
    let unit_iv = unit.unwrap_or_else(|| Interval::from_seconds(1.0));
    let unit_us = parse_integral_unit(&unit_iv);
    let (in_us, covered_us) = time_in_range_core(&s.ts, &s.vals, lower, upper, linear, gap);
    if covered_us == 0 {
        None
    } else {
        Some(in_us / (unit_us as f64))
    }
}

/// Per-bucket duration a gauge series_state spends inside [lower, upper].
#[pg_extern(immutable, parallel_safe)]
fn bucket_time_in_range(
    s: Option<series_state>,
    start: Option<TimestampWithTimeZone>,
    stop: Option<TimestampWithTimeZone>,
    width: Option<Interval>,
    lower: default!(Option<f64>, "NULL"),
    upper: default!(Option<f64>, "NULL"),
    method: default!(Option<&str>, "'linear'"),
    max_gap: default!(Option<Interval>, "NULL"),
    unit: default!(Option<Interval>, "'1 second'"),
) -> TableIterator<
    'static,
    (
        name!(bucket_start, TimestampWithTimeZone),
        name!(bucket_end, TimestampWithTimeZone),
        name!(duration, Option<f64>),
        name!(covered_seconds, f64),
        name!(gap_seconds, f64),
        name!(readings, i64),
        name!(status, String),
    ),
> {
    validate_range_bounds(lower, upper);
    let empty: Vec<(TimestampWithTimeZone, TimestampWithTimeZone, Option<f64>, f64, f64, i64, String)> = Vec::new();
    let (Some(s), Some(start), Some(stop), Some(width)) = (s, start, stop, width) else {
        return TableIterator::new(empty);
    };
    validate_series(&s);
    let linear = parse_integral_method(method.unwrap_or("linear"));
    let gap = parse_integral_max_gap(max_gap);
    let unit_iv = unit.unwrap_or_else(|| Interval::from_seconds(1.0));
    let unit_us = parse_integral_unit(&unit_iv);
    let w = interval_us(&width, "width");
    if w <= 0 {
        crate::points::error_hint(
            "yunbao: width must be > 0".to_string(),
            "Pass a positive interval for width, such as '15 minutes' or '1 hour'.",
        );
    }
    let (a0, b0) = (ts_us(start), ts_us(stop));
    if b0 > a0 && (b0 - a0) / w > 10_000_000 {
        error!("yunbao: bucket_time_in_range grid would exceed 10,000,000 buckets");
    }
    let mut rows = Vec::new();
    let mut t = a0;
    while t < b0 {
        let e = match t.checked_add(w) {
            Some(e) => e,
            None => break,
        };
        let (dur, cov_s, gap_s, readings, status) =
            eval_bucket_time_in_range(&s.ts, &s.vals, t, e, lower, upper, linear, gap, unit_us);
        rows.push((us_ts(t), us_ts(e), dur, cov_s, gap_s, readings, status.to_string()));
        t = e;
    }
    TableIterator::new(rows)
}

/// Build a series_state directly from parallel (ts[], val[]) arrays without unnest + re-aggregate.
#[pg_extern(immutable, parallel_safe)]
fn series_from_arrays(
    ts: Option<pgrx::Array<TimestampWithTimeZone>>,
    vals: Option<pgrx::Array<f64>>,
) -> Option<series_state> {
    let (ts, vals) = (ts?, vals?);
    if ts.len() != vals.len() {
        crate::points::error_hint(
            format!("yunbao: series_from_arrays array length mismatch ({} vs {})", ts.len(), vals.len()),
            "Ensure ts[] and val[] have identical length (e.g. from aligned array_agg calls).",
        );
    }
    let mut pts = Vec::with_capacity(ts.len());
    for (t_opt, v_opt) in ts.iter().zip(vals.iter()) {
        if let (Some(t), Some(v)) = (t_opt, v_opt) {
            if !v.is_finite() {
                crate::points::error_hint(
                    "yunbao: series_from_arrays values must be finite".to_string(),
                    "Filter out NaN/Infinity values before calling series_from_arrays.",
                );
            }
            pts.push(Pt { ts: ts_us(t), v, epoch: None });
        }
    }
    let sd = sort_dedup(&pts, true);
    if sd.pts.is_empty() {
        return None;
    }
    Some(series_state {
        v: 1,
        ts: sd.pts.iter().map(|p| p.ts).collect(),
        vals: sd.pts.iter().map(|p| p.v).collect(),
    })
}

// ---------------------------------------------------------------------------
// ASOF point-in-time lookup on series_state (0.4.0-dev)
// ---------------------------------------------------------------------------

fn eval_value_at(ts: &[i64], vals: &[f64], t: i64, linear: bool, max_gap: Option<i64>) -> Option<f64> {
    if ts.is_empty() {
        return None;
    }
    let j = ts.partition_point(|&x| x <= t);
    if j == 0 {
        return None;
    }
    let p = j - 1;
    if ts[p] == t {
        return Some(vals[p]);
    }
    if !linear {
        if max_gap.map_or(true, |g| t - ts[p] <= g) {
            Some(vals[p])
        } else {
            None
        }
    } else if j < ts.len() {
        let span = ts[j] - ts[p];
        if max_gap.map_or(true, |g| span <= g) {
            let f = (t - ts[p]) as f64 / (span as f64);
            Some(vals[p] + (vals[j] - vals[p]) * f)
        } else {
            None
        }
    } else {
        None
    }
}

/// ASOF point-in-time value lookup on series_state ('locf' or 'linear', honoring max_gap).
#[pg_extern(immutable, parallel_safe)]
fn value_at(
    s: Option<series_state>,
    at: Option<TimestampWithTimeZone>,
    method: default!(Option<&str>, "'locf'"),
    max_gap: default!(Option<Interval>, "NULL"),
) -> Option<f64> {
    let (s, at) = (s?, at?);
    validate_series(&s);
    let linear = parse_integral_method(method.unwrap_or("locf"));
    let gap = parse_integral_max_gap(max_gap);
    eval_value_at(&s.ts, &s.vals, ts_us(at), linear, gap)
}

/// Batch ASOF lookup on series_state for an array of timestamps, preserving input order.
#[pg_extern(immutable, parallel_safe)]
fn values_at(
    s: Option<series_state>,
    ats: Option<pgrx::Array<TimestampWithTimeZone>>,
    method: default!(Option<&str>, "'locf'"),
    max_gap: default!(Option<Interval>, "NULL"),
) -> TableIterator<'static, (name!(ts, TimestampWithTimeZone), name!(val, Option<f64>))> {
    let mut rows: Vec<(TimestampWithTimeZone, Option<f64>)> = Vec::new();
    let (Some(s), Some(ats)) = (s, ats) else {
        return TableIterator::new(rows);
    };
    validate_series(&s);
    let linear = parse_integral_method(method.unwrap_or("locf"));
    let gap = parse_integral_max_gap(max_gap);
    for t_opt in ats.iter() {
        if let Some(t) = t_opt {
            let v = eval_value_at(&s.ts, &s.vals, ts_us(t), linear, gap);
            rows.push((t, v));
        }
    }
    TableIterator::new(rows)
}

// ---------------------------------------------------------------------------
// Linear trend (OLS) & prediction on series_state (0.4.0-dev)
// ---------------------------------------------------------------------------

fn ols_core(ts: &[i64], vals: &[f64], unit_us: i64) -> Option<(f64, f64, f64, i64)> {
    let n = ts.len();
    if n < 2 {
        return None;
    }
    let t0 = ts[0];
    let u = unit_us as f64;
    let nf = n as f64;
    let mut sum_x = 0.0_f64;
    let mut sum_y = 0.0_f64;
    for i in 0..n {
        sum_x += ((ts[i] - t0) as f64) / u;
        sum_y += vals[i];
    }
    let mx = sum_x / nf;
    let my = sum_y / nf;
    let mut sxx = 0.0_f64;
    let mut sxy = 0.0_f64;
    let mut syy = 0.0_f64;
    for i in 0..n {
        let dx = ((ts[i] - t0) as f64) / u - mx;
        let dy = vals[i] - my;
        sxx += dx * dx;
        sxy += dx * dy;
        syy += dy * dy;
    }
    if sxx == 0.0 {
        return None;
    }
    let slope = sxy / sxx;
    let intercept = my - slope * mx;
    let r2 = if syy == 0.0 { 1.0 } else { ((sxy * sxy) / (sxx * syy)).clamp(0.0, 1.0) };
    Some((slope, intercept, r2, t0))
}

/// Ordinary least-squares linear trend on series_state (origin at first timestamp).
#[pg_extern(immutable, parallel_safe)]
fn linear_trend(
    s: Option<series_state>,
    unit: default!(Option<Interval>, "'1 second'"),
) -> TableIterator<
    'static,
    (
        name!(slope, f64),
        name!(intercept, f64),
        name!(r2, f64),
        name!(n, i64),
        name!(origin_ts, TimestampWithTimeZone),
    ),
> {
    let mut rows: Vec<(f64, f64, f64, i64, TimestampWithTimeZone)> = Vec::new();
    let Some(s) = s else {
        return TableIterator::new(rows);
    };
    validate_series(&s);
    let unit_iv = unit.unwrap_or_else(|| Interval::from_seconds(1.0));
    let unit_us = parse_integral_unit(&unit_iv);
    if let Some((slope, intercept, r2, t0)) = ols_core(&s.ts, &s.vals, unit_us) {
        rows.push((slope, intercept, r2, s.ts.len() as i64, us_ts(t0)));
    }
    TableIterator::new(rows)
}

/// Linearly extrapolate or evaluate the OLS trend of series_state at target_ts.
#[pg_extern(immutable, parallel_safe)]
fn predict_at(
    s: Option<series_state>,
    target_ts: Option<TimestampWithTimeZone>,
) -> Option<f64> {
    let (s, target_ts) = (s?, target_ts?);
    validate_series(&s);
    let (slope, intercept, _r2, t0) = ols_core(&s.ts, &s.vals, 1_000_000)?;
    let x = ((ts_us(target_ts) - t0) as f64) / 1_000_000.0;
    Some(intercept + slope * x)
}

// ---------------------------------------------------------------------------
// LTTB (Largest-Triangle-Three-Buckets) visual downsampling (0.4.0-dev)
// ---------------------------------------------------------------------------

/// Downsample a series_state to target_points while preserving visual peaks and valleys.
#[pg_extern(immutable, parallel_safe)]
fn lttb(
    s: Option<series_state>,
    target_points: Option<i32>,
) -> TableIterator<'static, (name!(ts, TimestampWithTimeZone), name!(val, f64))> {
    let mut rows: Vec<(TimestampWithTimeZone, f64)> = Vec::new();
    let (Some(s), Some(tp)) = (s, target_points) else {
        return TableIterator::new(rows);
    };
    validate_series(&s);
    if tp < 2 {
        error!("yunbao.lttb: target_points must be at least 2 (got {}); pass >= 2 so endpoints are preserved", tp);
    }
    let n = s.ts.len();
    if n == 0 {
        return TableIterator::new(rows);
    }
    let k = tp as usize;
    if n <= k {
        for i in 0..n {
            rows.push((us_ts(s.ts[i]), s.vals[i]));
        }
        return TableIterator::new(rows);
    }

    let t0 = s.ts[0];
    let x_at = |idx: usize| -> f64 { (s.ts[idx] - t0) as f64 };

    rows.reserve(k);
    // Always keep first point
    rows.push((us_ts(s.ts[0]), s.vals[0]));
    let mut a_idx: usize = 0;

    let bucket_size = ((n - 2) as f64) / ((k - 2) as f64);

    for i in 0..(k - 2) {
        // Next bucket average point (C)
        let avg_start = (((i + 1) as f64) * bucket_size).floor() as usize + 1;
        let avg_end = ((((i + 2) as f64) * bucket_size).floor() as usize + 1).min(n);
        let (avg_x, avg_y) = if avg_start >= n - 1 || avg_start >= avg_end {
            (x_at(n - 1), s.vals[n - 1])
        } else {
            let mut sx = 0.0_f64;
            let mut sy = 0.0_f64;
            let cnt = (avg_end - avg_start) as f64;
            for j in avg_start..avg_end {
                sx += x_at(j);
                sy += s.vals[j];
            }
            (sx / cnt, sy / cnt)
        };

        // Current bucket range
        let range_offs = ((i as f64) * bucket_size).floor() as usize + 1;
        let range_to = ((((i + 1) as f64) * bucket_size).floor() as usize + 1).min(n - 1);

        let ax = x_at(a_idx);
        let ay = s.vals[a_idx];
        let mut best_idx = range_offs;
        let mut max_area = -1.0_f64;

        for j in range_offs..range_to {
            let area = ((ax - avg_x) * (s.vals[j] - ay) - (ax - x_at(j)) * (avg_y - ay)).abs();
            if area > max_area {
                max_area = area;
                best_idx = j;
            }
        }
        rows.push((us_ts(s.ts[best_idx]), s.vals[best_idx]));
        a_idx = best_idx;
    }

    // Always keep last point
    rows.push((us_ts(s.ts[n - 1]), s.vals[n - 1]));
    TableIterator::new(rows)
}

// ---------------------------------------------------------------------------
// Bucket OHLC & continuous time-weighted statistics on series_state (0.4.0-dev)
// ---------------------------------------------------------------------------

/// Compute per-bucket Open/High/Low/Close over [start, stop) with step width.
#[pg_extern(immutable, parallel_safe)]
fn bucket_ohlc(
    s: Option<series_state>,
    start: Option<TimestampWithTimeZone>,
    stop: Option<TimestampWithTimeZone>,
    width: Option<Interval>,
) -> TableIterator<
    'static,
    (
        name!(bucket_start, TimestampWithTimeZone),
        name!(bucket_end, TimestampWithTimeZone),
        name!(open, Option<f64>),
        name!(high, Option<f64>),
        name!(low, Option<f64>),
        name!(close, Option<f64>),
        name!(readings, i64),
        name!(status, String),
    ),
> {
    let mut rows: Vec<(
        TimestampWithTimeZone,
        TimestampWithTimeZone,
        Option<f64>,
        Option<f64>,
        Option<f64>,
        Option<f64>,
        i64,
        String,
    )> = Vec::new();
    let (Some(s), Some(start), Some(stop), Some(width)) = (s, start, stop, width) else {
        return TableIterator::new(rows);
    };
    validate_series(&s);
    let step = parse_integral_unit(&width);
    let start_us = ts_us(start);
    let stop_us = ts_us(stop);
    if stop_us <= start_us {
        error!("yunbao.bucket_ohlc: stop must be greater than start");
    }

    let n = s.ts.len();
    let mut idx = s.ts.partition_point(|&t| t < start_us);
    let mut cur = start_us;
    while cur < stop_us {
        let b_end = (cur + step).min(stop_us);
        while idx < n && s.ts[idx] < cur {
            idx += 1;
        }
        let mut open_v: Option<f64> = None;
        let mut high_v = f64::NEG_INFINITY;
        let mut low_v = f64::INFINITY;
        let mut close_v: Option<f64> = None;
        let mut cnt: i64 = 0;

        while idx < n && s.ts[idx] < b_end {
            let v = s.vals[idx];
            if open_v.is_none() {
                open_v = Some(v);
            }
            if v > high_v {
                high_v = v;
            }
            if v < low_v {
                low_v = v;
            }
            close_v = Some(v);
            cnt += 1;
            idx += 1;
        }

        if cnt > 0 {
            rows.push((
                us_ts(cur),
                us_ts(b_end),
                open_v,
                Some(high_v),
                Some(low_v),
                close_v,
                cnt,
                "ok".to_string(),
            ));
        } else {
            rows.push((
                us_ts(cur),
                us_ts(b_end),
                None,
                None,
                None,
                None,
                0,
                "empty".to_string(),
            ));
        }
        cur = b_end;
    }

    TableIterator::new(rows)
}

/// Exact continuous time-weighted statistics (twa, stddev, min, max, open, close, coverage).
#[pg_extern(immutable, parallel_safe)]
fn time_weighted_stats(
    s: Option<series_state>,
    method: default!(Option<&str>, "'linear'"),
    max_gap: default!(Option<Interval>, "NULL"),
) -> TableIterator<
    'static,
    (
        name!(twa, Option<f64>),
        name!(stddev, Option<f64>),
        name!(min_val, f64),
        name!(max_val, f64),
        name!(open_val, f64),
        name!(close_val, f64),
        name!(covered_seconds, f64),
        name!(gap_seconds, f64),
        name!(readings, i64),
    ),
> {
    let mut rows: Vec<(Option<f64>, Option<f64>, f64, f64, f64, f64, f64, f64, i64)> = Vec::new();
    let Some(s) = s else {
        return TableIterator::new(rows);
    };
    validate_series(&s);
    let n = s.ts.len();
    if n == 0 {
        return TableIterator::new(rows);
    }
    let linear = parse_integral_method(method.unwrap_or("linear"));
    let gap_us = parse_integral_max_gap(max_gap);

    let open_val = s.vals[0];
    let close_val = s.vals[n - 1];
    let mut min_val = open_val;
    let mut max_val = open_val;
    for &v in &s.vals {
        if v < min_val {
            min_val = v;
        }
        if v > max_val {
            max_val = v;
        }
    }

    // Shift by open_val for numerical stability in second moment
    let v_ref = open_val;
    let mut covered_us: i128 = 0;
    let mut gap_total_us: i128 = 0;
    let mut sum_m1 = 0.0_f64;
    let mut sum_m2 = 0.0_f64;

    for i in 0..(n - 1) {
        let dt = s.ts[i + 1] - s.ts[i];
        if dt <= 0 {
            continue;
        }
        if gap_us.is_some_and(|g| dt > g) {
            gap_total_us += dt as i128;
            continue;
        }
        covered_us += dt as i128;
        let dt_s = (dt as f64) / 1_000_000.0;
        let d0 = s.vals[i] - v_ref;
        let d1 = s.vals[i + 1] - v_ref;
        if linear {
            sum_m1 += 0.5 * (d0 + d1) * dt_s;
            sum_m2 += ((d0 * d0 + d0 * d1 + d1 * d1) / 3.0) * dt_s;
        } else {
            sum_m1 += d0 * dt_s;
            sum_m2 += d0 * d0 * dt_s;
        }
    }

    let covered_s = (covered_us as f64) / 1_000_000.0;
    let gap_s = (gap_total_us as f64) / 1_000_000.0;
    let (twa, stddev) = if covered_us > 0 {
        let mean_d = sum_m1 / covered_s;
        let var = (sum_m2 / covered_s - mean_d * mean_d).max(0.0);
        (Some(v_ref + mean_d), Some(var.sqrt()))
    } else {
        (None, None)
    };

    rows.push((
        twa,
        stddev,
        min_val,
        max_val,
        open_val,
        close_val,
        covered_s,
        gap_s,
        n as i64,
    ));
    TableIterator::new(rows)
}
