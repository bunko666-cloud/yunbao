//! counter_series_agg + bucket_usage / bucket_demand: per-bucket usage interpolated at bucket
//! boundaries, so nothing leaks across boundaries and empty buckets do not vanish.
//! Model (DESIGN.md 8.6): A(t_0)=0, A(t_i)=A(t_{i-1})+step_i (same step rule as counter_agg:
//! reset policy, ignore policy, epoch change = 0). U(t) = linear interpolation of A, clamped to
//! A(t_0) before the first and A(t_n) after the last reading. usage(bucket) = U(end) - U(start).
use crate::points::*;
use pgrx::prelude::*;
use pgrx::Internal;
use serde::{Deserialize, Serialize};

#[allow(non_camel_case_types)]
#[derive(PostgresType, Serialize, Deserialize, Clone, Debug)]
pub struct counter_series_state {
    pub v: u32,
    pub policy: String,
    pub ts: Vec<i64>,
    pub vals: Vec<f64>,
    pub epochs: Vec<Option<i64>>,
}

#[pg_extern(immutable, parallel_safe)]
fn yb_counter_series_final(state: Option<Internal>) -> Option<counter_series_state> {
    let st = state?;
    let s = unsafe { st.get::<PointsState>() }?;
    let policy = s.policy.unwrap_or(POLICY_RESET);
    let sd = sort_dedup(&s.pts, true);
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
    })
}

fn validate(s: &counter_series_state) -> u8 {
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
    let mut a = Vec::with_capacity(vals.len());
    let mut acc = 0.0f64;
    a.push(0.0);
    for i in 1..vals.len() {
        if epochs[i] == epochs[i - 1] {
            let d = vals[i] - vals[i - 1];
            if d >= 0.0 {
                acc += d;
            } else if policy == POLICY_RESET {
                acc += vals[i];
            }
        }
        a.push(acc);
    }
    a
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
    pub status: &'static str,
}

pub fn eval_bucket(ts: &[i64], a: &[f64], start: i64, end: i64, max_gap: Option<i64>) -> BucketOut {
    if end <= start {
        error!("yunbao: bucket end must be after bucket start ({} .. {})", ts_text(start), ts_text(end));
    }
    let n = ts.len();
    let lo = ts.partition_point(|&x| x < start);
    let hi = ts.partition_point(|&x| x < end);
    let readings = (hi - lo) as i64;
    if end <= ts[0] || start >= ts[n - 1] {
        // entirely outside the data range (a bucket starting exactly at the last reading is outside too)
        return BucketOut { start, end, usage: None, readings, max_span_s: None, status: "no_data" };
    }
    let usage = u_at(ts, a, end) - u_at(ts, a, start);
    // reading pairs (i-1, i) that overlap the open bucket (start, end)
    let i_lo = ts.partition_point(|&x| x <= start).max(1);
    let i_hi = ts.partition_point(|&x| x < end).min(n - 1);
    let mut span: i64 = 0;
    let mut i = i_lo;
    while i <= i_hi {
        span = span.max(ts[i] - ts[i - 1]);
        i += 1;
    }
    let partial = start < ts[0] || end > ts[n - 1];
    let status = if partial {
        "partial"
    } else if max_gap.is_some_and(|g| span > g) {
        "gap"
    } else {
        "ok"
    };
    BucketOut { start, end, usage: Some(usage), readings, max_span_s: Some(span as f64 / 1e6), status }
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

type GridRow = (TimestampWithTimeZone, TimestampWithTimeZone, Option<f64>, i64, Option<f64>, String);

fn grid(s: &counter_series_state, start: TimestampWithTimeZone, stop: TimestampWithTimeZone, width: &Interval, max_gap: Option<Interval>) -> Vec<BucketOut> {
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
    let a = cumulative(&s.vals, &s.epochs, policy);
    let mut out = Vec::new();
    let mut t = a0;
    while t < b0 {
        let e = match t.checked_add(w) {
            Some(e) => e,
            None => break,
        };
        out.push(eval_bucket(&s.ts, &a, t, e, g));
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
) -> TableIterator<
    'static,
    (
        name!(bucket_start, TimestampWithTimeZone),
        name!(bucket_end, TimestampWithTimeZone),
        name!(usage, Option<f64>),
        name!(readings, i64),
        name!(max_span_seconds, Option<f64>),
        name!(status, String),
    ),
> {
    let rows: Vec<GridRow> = grid(&s, start, stop, &width, max_gap)
        .into_iter()
        .map(|b| (us_ts(b.start), us_ts(b.end), b.usage, b.readings, b.max_span_s, b.status.to_string()))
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
    let rows: Vec<(TimestampWithTimeZone, TimestampWithTimeZone, Option<f64>, String)> = grid(&s, start, stop, &width, max_gap)
        .into_iter()
        .map(|b| (us_ts(b.start), us_ts(b.end), b.usage.map(|u| u / hours), b.status.to_string()))
        .collect();
    TableIterator::new(rows)
}

/// Core for arbitrary buckets (wrapped by the SQL function bucket_usage(state, tstzrange[], interval)).
#[pg_extern(immutable, parallel_safe)]
fn yb_bucket_usage_arrays(
    s: counter_series_state,
    starts: Vec<Option<TimestampWithTimeZone>>,
    ends: Vec<Option<TimestampWithTimeZone>>,
    max_gap: Option<Interval>,
) -> TableIterator<
    'static,
    (
        name!(idx, i32),
        name!(bucket_start, TimestampWithTimeZone),
        name!(bucket_end, TimestampWithTimeZone),
        name!(usage, Option<f64>),
        name!(readings, i64),
        name!(max_span_seconds, Option<f64>),
        name!(status, String),
    ),
> {
    let policy = validate(&s);
    if starts.len() != ends.len() {
        error!("yunbao: starts and ends must have the same length");
    }
    let g = gap_us(max_gap);
    let a = cumulative(&s.vals, &s.epochs, policy);
    let mut rows = Vec::with_capacity(starts.len());
    for (k, (st, en)) in starts.into_iter().zip(ends).enumerate() {
        let (Some(st), Some(en)) = (st, en) else {
            error!("yunbao: bucket {} has a NULL or infinite bound (ranges must be finite and non-empty)", k + 1);
        };
        let b = eval_bucket(&s.ts, &a, ts_us(st), ts_us(en), g);
        rows.push(((k + 1) as i32, us_ts(b.start), us_ts(b.end), b.usage, b.readings, b.max_span_s, b.status.to_string()));
    }
    TableIterator::new(rows)
}
