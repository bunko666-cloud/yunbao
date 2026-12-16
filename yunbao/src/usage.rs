//! counter_series_agg + bucket_usage / bucket_demand: per-bucket usage interpolated at bucket
//! boundaries, so nothing leaks across boundaries and empty buckets do not vanish.
//! Model (DESIGN.md 8.6): A(t_0)=0, A(t_i)=A(t_{i-1})+step_i (same step rule as counter_agg:
//! reset policy, ignore policy, epoch change = 0). U(t) = linear interpolation of A, clamped to
//! A(t_0) before the first and A(t_n) after the last reading. usage(bucket) = U(end) - U(start).
//! v0.3: snap (D11, DESIGN 15.7), epoch_change + unknown_seconds (D9, 15.5), on_gap (D10, 15.6).
use crate::points::*;
use pgrx::prelude::*;
use pgrx::{pg_sys, Internal};
use serde::{Deserialize, Serialize};

#[allow(non_camel_case_types)]
#[derive(PostgresType, Serialize, Deserialize, Clone, Debug)]
pub struct counter_series_state {
    pub v: u32,
    pub policy: String,
    pub ts: Vec<i64>,
    pub vals: Vec<f64>,
    pub epochs: Vec<Option<i64>>,
    /// D11 snap grid (us) and tolerance (us); null when the state was built without snapping.
    #[serde(default)]
    pub snap_us: Option<i64>,
    #[serde(default)]
    pub snap_tolerance_us: Option<i64>,
    /// readings moved to a grid point / kept because they were outside the tolerance / merged as duplicates
    #[serde(default)]
    pub snapped: i64,
    #[serde(default)]
    pub snap_outliers: i64,
    #[serde(default)]
    pub snap_merged: i64,
    #[serde(default)]
    pub rollover_max: Option<f64>,
    #[serde(default)]
    pub rollover_step: Option<f64>,
    #[serde(default)]
    pub rollover_near_max: Option<f64>,
    #[serde(default)]
    pub rollover_near_zero: Option<f64>,
}

fn rollover_of(s: &counter_series_state) -> Option<Rollover> {
    s.rollover_max.map(|max| Rollover {
        max,
        step: s.rollover_step.unwrap_or(1.0),
        near_max: s.rollover_near_max.unwrap_or(0.0),
        near_zero: s.rollover_near_zero.unwrap_or(0.0),
    })
}

pub struct SnapStats {
    pub snapped: i64,
    pub outliers: i64,
    pub merged: i64,
}

/// Nearest grid point k*grid (grid origin = 2000-01-01 00:00 UTC); ties go to the earlier point.
pub fn nearest(ts: i64, grid: i64) -> (i64, i64) {
    let r = ts.rem_euclid(grid);
    if r * 2 <= grid { (ts - r, r) } else { (ts - r + grid, grid - r) }
}

/// Snap readings within tolerance to the nearest grid point; dedupe equal values; ERROR on conflicts.
pub fn apply_snap(pts: &[Pt], grid: i64, tol: i64) -> (Vec<Pt>, SnapStats) {
    let mut st = SnapStats { snapped: 0, outliers: 0, merged: 0 };
    let mut v: Vec<(Pt, i64)> = Vec::with_capacity(pts.len());
    for p in pts {
        let (g, dist) = nearest(p.ts, grid);
        if dist <= tol {
            if dist != 0 {
                st.snapped += 1;
            }
            v.push((Pt { ts: g, ..*p }, p.ts));
        } else {
            st.outliers += 1;
            v.push((*p, p.ts));
        }
    }
    v.sort_by(|a, b| a.0.ts.cmp(&b.0.ts).then(a.1.cmp(&b.1)));
    let mut out: Vec<(Pt, i64)> = Vec::with_capacity(v.len());
    for (p, orig) in v {
        if let Some((lp, lorig)) = out.last() {
            if lp.ts == p.ts && *lorig != orig {
                if lp.v == p.v && lp.epoch == p.epoch {
                    st.merged += 1;
                    continue;
                }
                if lp.v == p.v {
                    let ep = |e: Option<i64>| e.map_or("NULL".to_string(), |x| x.to_string());
                    error!(
                        "yunbao: readings at {} and {} both snap to {} with the same value {} but different epochs ({} vs {})",
                        ts_plain(*lorig), ts_plain(orig), ts_plain(p.ts), p.v, ep(lp.epoch), ep(p.epoch)
                    );
                }
                crate::points::error_hint(
                    format!(
                        "yunbao: readings at {} and {} both snap to {} with different values ({} vs {})",
                        ts_plain(*lorig), ts_plain(orig), ts_plain(p.ts), lp.v, p.v
                    ),
                    "Check whether the readings were imported twice, or adjust snap_tolerance.",
                );
            }
        }
        out.push((p, orig));
    }
    (out.into_iter().map(|x| x.0).collect(), st)
}

#[pg_extern(immutable, parallel_safe)]
fn yb_counter_series_final(state: Option<Internal>) -> Option<counter_series_state> {
    let st = state?;
    let s = unsafe { st.get::<PointsState>() }?;
    let policy = s.policy.unwrap_or(POLICY_RESET);
    let (pts, stats) = match s.snap {
        Some((g, t)) => {
            let (p, x) = apply_snap(&s.pts, g, t);
            (p, Some(x))
        }
        None => (s.pts.clone(), None),
    };
    let sd = sort_dedup(&pts, true);
    if sd.pts.is_empty() {
        return None;
    }
    if policy == POLICY_RESET {
        if let Some(bad) = sd.pts.iter().find(|x| x.v < 0.0) {
            error!("yunbao: counter value {} at {} is negative; policy 'reset' requires values >= 0", bad.v, ts_text(bad.ts));
        }
    }
    Some(counter_series_state {
        v: 1,
        policy: policy_name(policy).to_string(),
        ts: sd.pts.iter().map(|p| p.ts).collect(),
        vals: sd.pts.iter().map(|p| p.v).collect(),
        epochs: sd.pts.iter().map(|p| p.epoch).collect(),
        snap_us: s.snap.map(|x| x.0),
        snap_tolerance_us: s.snap.map(|x| x.1),
        snapped: stats.as_ref().map_or(0, |x| x.snapped),
        snap_outliers: stats.as_ref().map_or(0, |x| x.outliers),
        snap_merged: stats.as_ref().map_or(0, |x| x.merged),
        rollover_max: s.rollover.map(|r| r.max),
        rollover_step: s.rollover.map(|r| r.step),
        rollover_near_max: s.rollover.map(|r| r.near_max),
        rollover_near_zero: s.rollover.map(|r| r.near_zero),
    })
}

/// counter_series_agg(ts, value, policy, epoch, snap, snap_tolerance) (D11).
#[pg_extern(immutable, parallel_safe)]
#[allow(clippy::too_many_arguments)]
fn yb_counter_series_trans_snap(
    state: Option<Internal>,
    ts: Option<TimestampWithTimeZone>,
    value: Option<f64>,
    policy: Option<&str>,
    epoch: Option<i64>,
    snap: Option<Interval>,
    snap_tolerance: Option<Interval>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    let pol = Some(policy.map(parse_policy).unwrap_or(POLICY_RESET));
    let sn = match (snap, snap_tolerance) {
        (None, None) => None,
        (Some(g), Some(t)) => {
            let g = interval_us(&g, "snap");
            if g <= 0 {
                error!("yunbao: snap must be > 0");
            }
            let t = interval_us(&t, "snap_tolerance");
            if t < 0 {
                error!("yunbao: snap_tolerance must be >= 0");
            }
            Some((g, t))
        }
        _ => error!("yunbao: snap and snap_tolerance must be given together (both NULL = no snapping)"),
    };
    let ex = Extra { snap: sn, ..Extra::default() };
    unsafe { push_ex(state, fcinfo, "counter_series_agg", ts, value, epoch, pol, None, None, ex) }
}

/// counter_series_agg(..., rollover_max, rollover_step, rollover_near_max, rollover_near_zero).
#[pg_extern(immutable, parallel_safe)]
#[allow(clippy::too_many_arguments)]
fn yb_counter_series_trans_roll(
    state: Option<Internal>,
    ts: Option<TimestampWithTimeZone>,
    value: Option<f64>,
    policy: Option<&str>,
    epoch: Option<i64>,
    snap: Option<Interval>,
    snap_tolerance: Option<Interval>,
    rollover_max: Option<f64>,
    rollover_step: Option<f64>,
    rollover_near_max: Option<f64>,
    rollover_near_zero: Option<f64>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    let pol = Some(policy.map(parse_policy).unwrap_or(POLICY_RESET));
    let sn = match (snap, snap_tolerance) {
        (None, None) => None,
        (Some(g), Some(t)) => {
            let g = interval_us(&g, "snap");
            if g <= 0 {
                error!("yunbao: snap must be > 0");
            }
            let t = interval_us(&t, "snap_tolerance");
            if t < 0 {
                error!("yunbao: snap_tolerance must be >= 0");
            }
            Some((g, t))
        }
        _ => error!("yunbao: snap and snap_tolerance must be given together (both NULL = no snapping)"),
    };
    let ex = Extra {
        snap: sn,
        rollover: parse_rollover(rollover_max, rollover_step, rollover_near_max, rollover_near_zero),
        ..Extra::default()
    };
    unsafe { push_ex(state, fcinfo, "counter_series_agg", ts, value, epoch, pol, None, None, ex) }
}

/// Number of readings that were outside snap_tolerance and kept their own time (D11).
#[pg_extern(immutable, parallel_safe)]
fn snap_outliers(s: counter_series_state) -> i64 {
    validate(&s);
    s.snap_outliers
}

pub fn validate(s: &counter_series_state) -> u8 {
    if s.v != 1 {
        error!("yunbao: unsupported counter_series_state version {}", s.v);
    }
    let n = s.ts.len();
    if n == 0 || s.vals.len() != n || s.epochs.len() != n || s.ts.windows(2).any(|w| w[0] >= w[1]) {
        error!("yunbao: invalid counter_series_state (ts must be strictly increasing; arrays of equal non-zero length)");
    }
    parse_policy(&s.policy)
}

/// Adjusted cumulative usage at each reading.
pub fn cumulative(vals: &[f64], epochs: &[Option<i64>], policy: u8) -> Vec<f64> {
    cumulative_roll(vals, epochs, policy, None).0
}

/// Adjusted cumulative usage, plus a flag per reading that the step into that reading was a rollover.
pub fn cumulative_roll(vals: &[f64], epochs: &[Option<i64>], policy: u8, rollover: Option<Rollover>) -> (Vec<f64>, Vec<bool>) {
    let mut a = Vec::with_capacity(vals.len());
    let mut rolled = vec![false; vals.len()];
    let mut acc = 0.0f64;
    a.push(0.0);
    for i in 1..vals.len() {
        if epochs[i] == epochs[i - 1] {
            let d = vals[i] - vals[i - 1];
            if d >= 0.0 {
                acc += d;
            } else if let Some(r) = rollover {
                if is_rollover(vals[i - 1], vals[i], r) {
                    acc += rollover_usage(vals[i - 1], vals[i], r);
                    rolled[i] = true;
                } else if policy == POLICY_RESET {
                    acc += vals[i];
                }
            } else if policy == POLICY_RESET {
                acc += vals[i];
            }
        }
        a.push(acc);
    }
    (a, rolled)
}

pub fn u_at(ts: &[i64], a: &[f64], t: i64) -> f64 {
    let n = ts.len();
    if t <= ts[0] {
        return a[0];
    }
    if t >= ts[n - 1] {
        return a[n - 1];
    }
    let i = ts.partition_point(|&x| x <= t); // 1..=n-1, ts[i-1] <= t < ts[i]
    let (t0, t1) = (ts[i - 1], ts[i]);
    if t == t0 {
        return a[i - 1];
    }
    a[i - 1] + (a[i] - a[i - 1]) * ((t - t0) as f64 / (t1 - t0) as f64)
}

pub struct BucketOut {
    pub start: i64,
    pub end: i64,
    pub usage: Option<f64>,
    pub readings: i64,
    pub max_span_s: Option<f64>,
    pub unknown_s: Option<f64>,
    pub rollover_count: i64,
    pub status: &'static str,
}

pub const ON_GAP_INTERPOLATE: u8 = 1;
pub const ON_GAP_NULL: u8 = 2;

pub fn parse_on_gap(s: Option<&str>, max_gap: Option<i64>) -> u8 {
    let m = match s.map(|x| x.trim().to_ascii_lowercase()) {
        None => ON_GAP_INTERPOLATE,
        Some(x) if x == "interpolate" => ON_GAP_INTERPOLATE,
        Some(x) if x == "null" => ON_GAP_NULL,
        Some(x) => crate::points::error_hint(
            format!("yunbao: unknown on_gap \"{x}\" (expected 'interpolate' or 'null')"),
            "Use on_gap 'interpolate' or 'null'.",
        ),
    };
    if m == ON_GAP_NULL && max_gap.is_none() {
        error!("yunbao: on_gap => 'null' requires max_gap (without a threshold there is no gap)");
    }
    m
}

/// Status priority (DESIGN 15.5): no_data > epoch_change > gap > partial > ok.
pub fn eval_bucket(ts: &[i64], a: &[f64], epochs: &[Option<i64>], rolled: &[bool], start: i64, end: i64, max_gap: Option<i64>, on_gap: u8) -> BucketOut {
    if end <= start {
        error!("yunbao: bucket end must be after bucket start ({} .. {})", ts_text(start), ts_text(end));
    }
    let n = ts.len();
    let lo = ts.partition_point(|&x| x < start);
    let hi = ts.partition_point(|&x| x < end);
    let readings = (hi - lo) as i64;
    if end <= ts[0] || start >= ts[n - 1] {
        // entirely outside the data range (a bucket starting exactly at the last reading is outside too)
        return BucketOut { start, end, usage: None, readings, max_span_s: None, unknown_s: None, rollover_count: 0, status: "no_data" };
    }
    let mut usage = Some(u_at(ts, a, end) - u_at(ts, a, start));
    // reading pairs (i-1, i) that overlap the open bucket (start, end)
    let i_lo = ts.partition_point(|&x| x <= start).max(1);
    let i_hi = ts.partition_point(|&x| x < end).min(n - 1);
    let mut span: i64 = 0;
    let mut unknown: i64 = 0;
    let mut i = i_lo;
    while i <= i_hi {
        span = span.max(ts[i] - ts[i - 1]);
        if epochs[i] != epochs[i - 1] {
            let ov = ts[i].min(end) - ts[i - 1].max(start);
            if ov > 0 {
                unknown += ov;
            }
        }
        i += 1;
    }
    let crosses_gap = max_gap.is_some_and(|g| span > g);
    let partial = start < ts[0] || end > ts[n - 1];
    let has_epoch_step = (i_lo..=i_hi).any(|k| k >= 1 && k < n && epochs[k] != epochs[k - 1]);
    let status = if has_epoch_step {
        "epoch_change"
    } else if crosses_gap {
        "gap"
    } else if partial {
        "partial"
    } else {
        "ok"
    };
    if crosses_gap && on_gap == ON_GAP_NULL {
        usage = None;
    }
    let mut rollover_count = 0i64;
    for (i, flag) in rolled.iter().enumerate() {
        if *flag && start < ts[i] && ts[i] <= end {
            rollover_count += 1;
        }
    }
    BucketOut { start, end, usage, readings, max_span_s: Some(span as f64 / 1e6), unknown_s: Some(unknown as f64 / 1e6), rollover_count, status }
}

fn gap_us(max_gap: Option<Interval>) -> Option<i64> {
    max_gap.map(|i| {
        let u = interval_us(&i, "max_gap");
        if u <= 0 {
            error!("yunbao: max_gap must be > 0");
        }
        u
    })
}

type GridRow = (TimestampWithTimeZone, TimestampWithTimeZone, Option<f64>, i64, Option<f64>, Option<f64>, i64, String);

fn grid(s: &counter_series_state, start: TimestampWithTimeZone, stop: TimestampWithTimeZone, width: &Interval, max_gap: Option<Interval>, on_gap: Option<&str>) -> Vec<BucketOut> {
    let policy = validate(s);
    let w = interval_us(width, "width");
    if w <= 0 {
        error!("yunbao: width must be > 0");
    }
    let (a0, b0) = (ts_us(start), ts_us(stop));
    if b0 > a0 && (b0 - a0) / w > 10_000_000 {
        error!("yunbao: bucket grid would exceed 10,000,000 buckets");
    }
    let g = gap_us(max_gap);
    let og = parse_on_gap(on_gap, g);
    let (a, rolled) = cumulative_roll(&s.vals, &s.epochs, policy, rollover_of(&s));
    let mut out = Vec::new();
    let mut t = a0;
    while t < b0 {
        let e = match t.checked_add(w) {
            Some(e) => e,
            None => break,
        };
        out.push(eval_bucket(&s.ts, &a, &s.epochs, &rolled, t, e, g, og));
        t = e;
    }
    out
}

/// Per-bucket usage on the fixed grid [start, stop) with step width (no months; 1 day = 24 h).
#[pg_extern(immutable, parallel_safe)]
fn bucket_usage(
    s: counter_series_state,
    start: TimestampWithTimeZone,
    stop: TimestampWithTimeZone,
    width: Interval,
    max_gap: default!(Option<Interval>, "NULL"),
    on_gap: default!(Option<&str>, "'interpolate'"),
) -> TableIterator<
    'static,
    (
        name!(bucket_start, TimestampWithTimeZone),
        name!(bucket_end, TimestampWithTimeZone),
        name!(usage, Option<f64>),
        name!(readings, i64),
        name!(max_span_seconds, Option<f64>),
        name!(unknown_seconds, Option<f64>),
        name!(rollover_count, i64),
        name!(status, String),
    ),
> {
    let rows: Vec<GridRow> = grid(&s, start, stop, &width, max_gap, on_gap)
        .into_iter()
        .map(|b| (us_ts(b.start), us_ts(b.end), b.usage, b.readings, b.max_span_s, b.unknown_s, b.rollover_count, b.status.to_string()))
        .collect();
    TableIterator::new(rows)
}

/// Average rate per hour in each bucket (kWh readings -> kW), e.g. 15-minute demand.
#[pg_extern(immutable, parallel_safe)]
fn bucket_demand(
    s: counter_series_state,
    start: TimestampWithTimeZone,
    stop: TimestampWithTimeZone,
    width: default!(Interval, "'15 minutes'"),
    max_gap: default!(Option<Interval>, "NULL"),
    on_gap: default!(Option<&str>, "'interpolate'"),
) -> TableIterator<
    'static,
    (
        name!(bucket_start, TimestampWithTimeZone),
        name!(bucket_end, TimestampWithTimeZone),
        name!(demand, Option<f64>),
        name!(status, String),
    ),
> {
    let hours = interval_us(&width, "width") as f64 / 3_600_000_000.0;
    let rows: Vec<(TimestampWithTimeZone, TimestampWithTimeZone, Option<f64>, String)> = grid(&s, start, stop, &width, max_gap, on_gap)
        .into_iter()
        .map(|b| (us_ts(b.start), us_ts(b.end), b.usage.map(|u| u / hours), b.status.to_string()))
        .collect();
    TableIterator::new(rows)
}

/// Core for arbitrary buckets (wrapped by the SQL function bucket_usage(state, tstzrange[], interval, text)).
#[pg_extern(immutable, parallel_safe)]
fn yb_bucket_usage_arrays(
    s: counter_series_state,
    starts: Vec<Option<TimestampWithTimeZone>>,
    ends: Vec<Option<TimestampWithTimeZone>>,
    max_gap: Option<Interval>,
    on_gap: Option<&str>,
) -> TableIterator<
    'static,
    (
        name!(idx, i32),
        name!(bucket_start, TimestampWithTimeZone),
        name!(bucket_end, TimestampWithTimeZone),
        name!(usage, Option<f64>),
        name!(readings, i64),
        name!(max_span_seconds, Option<f64>),
        name!(unknown_seconds, Option<f64>),
        name!(rollover_count, i64),
        name!(status, String),
    ),
> {
    let policy = validate(&s);
    if starts.len() != ends.len() {
        error!("yunbao: starts and ends must have the same length");
    }
    let g = gap_us(max_gap);
    let og = parse_on_gap(on_gap, g);
    let (a, rolled) = cumulative_roll(&s.vals, &s.epochs, policy, rollover_of(&s));
    let mut rows = Vec::with_capacity(starts.len());
    for (k, (st, en)) in starts.into_iter().zip(ends).enumerate() {
        let (Some(st), Some(en)) = (st, en) else {
            error!("yunbao: bucket {} has a NULL or infinite bound (ranges must be finite and non-empty)", k + 1);
        };
        let b = eval_bucket(&s.ts, &a, &s.epochs, &rolled, ts_us(st), ts_us(en), g, og);
        rows.push(((k + 1) as i32, us_ts(b.start), us_ts(b.end), b.usage, b.readings, b.max_span_s, b.unknown_s, b.rollover_count, b.status.to_string()));
    }
    TableIterator::new(rows)
}
