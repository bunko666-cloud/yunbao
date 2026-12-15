//! quality_agg: data-quality counts in one pass. Rules in DESIGN.md 8.4.
use crate::points::*;
use pgrx::prelude::*;
use pgrx::{pg_sys, Internal, JsonB};
use serde_json::json;

#[pg_extern(immutable, parallel_safe)]
fn yb_quality_trans(
    state: Option<Internal>,
    ts: Option<TimestampWithTimeZone>,
    value: Option<f64>,
    max_gap: Option<Interval>,
    spike_threshold: Option<f64>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    let g = max_gap.map(|i| {
        let u = interval_us(&i, "max_gap");
        if u <= 0 {
            error!("yunbao: max_gap must be > 0");
        }
        u
    });
    let th = spike_threshold.map(|t| {
        if !(t.is_finite() && t > 0.0) {
            error!("yunbao: spike_threshold must be a finite value > 0");
        }
        t
    });
    unsafe { push(state, fcinfo, "quality_agg", ts, value, None, None, g, th) }
}

#[pg_extern(immutable, parallel_safe)]
fn yb_quality_final(state: Option<Internal>) -> Option<JsonB> {
    let st = state?;
    let s = unsafe { st.get::<PointsState>() }?;
    let rows = s.pts.len();
    let sd = sort_dedup(&s.pts, false);
    let p = &sd.pts;
    if p.is_empty() {
        return None;
    }
    let n = p.len();
    let mut max_gap: i64 = 0;
    let mut gaps: i64 = 0;
    for i in 1..n {
        let dt = p[i].ts - p[i - 1].ts;
        max_gap = max_gap.max(dt);
        if let Some(g) = s.gap_us {
            if dt > g {
                gaps += 1;
            }
        }
    }
    let mut spike = vec![false; n];
    let mut dip = vec![false; n];
    if let Some(th) = s.thr {
        for i in 1..n.saturating_sub(1) {
            let (a, b, c) = (p[i - 1].v, p[i].v, p[i + 1].v);
            spike[i] = b - a > th && b - c > th;
            dip[i] = a - b > th && c - b > th;
        }
    }
    let (mut neg, mut neg_other) = (0i64, 0i64);
    for i in 1..n {
        if p[i].v < p[i - 1].v {
            neg += 1;
            if !(dip[i] || spike[i - 1]) {
                neg_other += 1;
            }
        }
    }
    let spikes = spike.iter().filter(|x| **x).count();
    let dips = dip.iter().filter(|x| **x).count();
    let thr_on = s.thr.is_some();
    Some(JsonB(json!({
        "v": 1,
        "rows": rows,
        "points": n,
        "duplicates": sd.duplicates,
        "conflicts": sd.conflicts,
        "first_ts": us_ts(p[0].ts),
        "last_ts": us_ts(p[n - 1].ts),
        "max_gap_seconds": max_gap as f64 / 1e6,
        "gap_threshold_seconds": s.gap_us.map(|g| g as f64 / 1e6),
        "gaps": s.gap_us.map(|_| gaps),
        "spike_threshold": s.thr,
        "spikes": if thr_on { Some(spikes) } else { None },
        "dips": if thr_on { Some(dips) } else { None },
        "negative_deltas": neg,
        "negative_deltas_unexplained": if thr_on { Some(neg_other) } else { None },
    })))
}
