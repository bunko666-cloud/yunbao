//! explain(state) -> jsonb: human-readable view of public states (D3, DESIGN 15.1).
//! States keep int8 microseconds; explain renders times as UTC text and marks the output timezone UTC.
use crate::counter::{counter_state, validate as validate_counter};
use crate::icounter::{icounter_state, validate_icounter};
use crate::points::us_ts;
use crate::series::series_state;
use crate::state::{state_state, validate_state};
use crate::usage::{counter_series_state, validate as validate_cseries};
use pgrx::prelude::*;
use pgrx::JsonB;
use serde_json::{json, Value};

fn t(us: i64) -> Value {
    let text = us_ts(us)
        .to_iso_string_with_timezone("UTC")
        .unwrap_or_else(|_| error!("yunbao: cannot format timestamp in UTC"));
    Value::String(text)
}
fn ot(us: Option<i64>) -> Value {
    us.map(t).unwrap_or(Value::Null)
}

#[pg_extern(stable, parallel_safe, name = "explain")]
fn explain_counter(cs: counter_state) -> JsonB {
    validate_counter(&cs);
    JsonB(json!({
        "type": "counter_state",
        "timezone": "UTC",
        "v": cs.v,
        "policy": cs.policy,
        "n": cs.n,
        "first_ts": t(cs.first_ts),
        "first_val": cs.first_val,
        "first_epoch": cs.first_epoch,
        "last_ts": t(cs.last_ts),
        "last_val": cs.last_val,
        "last_epoch": cs.last_epoch,
        "span_seconds": (cs.last_ts - cs.first_ts) as f64 / 1e6,
        "delta": cs.delta,
        "drops": cs.drops,
        "epoch_changes": cs.epoch_changes,
        "bucket_start": ot(cs.bucket_start),
        "bucket_end": ot(cs.bucket_end),
        "skipped_gaps": cs.skipped_gaps,
        "rollover_count": cs.rollover_count,
        "rollover_max": cs.rollover_max,
        "rollover_step": cs.rollover_step,
        "rollover_near_max": cs.rollover_near_max,
        "rollover_near_zero": cs.rollover_near_zero,
    }))
}

#[pg_extern(stable, parallel_safe, name = "explain")]
fn explain_counter_series(s: counter_series_state) -> JsonB {
    validate_cseries(&s);
    let n = s.ts.len();
    let mut ep: Vec<Option<i64>> = s.epochs.clone();
    ep.sort();
    ep.dedup();
    let points: Vec<Value> = (0..n).map(|i| json!({"ts": t(s.ts[i]), "val": s.vals[i], "epoch": s.epochs[i]})).collect();
    let snap = match s.snap_us {
        Some(g) => json!({
            "grid_seconds": g as f64 / 1e6,
            "tolerance_seconds": s.snap_tolerance_us.map(|x| x as f64 / 1e6),
            "snapped": s.snapped,
            "outliers": s.snap_outliers,
            "merged": s.snap_merged,
        }),
        None => Value::Null,
    };
    JsonB(json!({
        "type": "counter_series_state",
        "timezone": "UTC",
        "v": s.v,
        "policy": s.policy,
        "n": n,
        "first_ts": t(s.ts[0]),
        "last_ts": t(s.ts[n - 1]),
        "span_seconds": (s.ts[n - 1] - s.ts[0]) as f64 / 1e6,
        "epochs": ep.len(),
        "snap": snap,
        "rollover_max": s.rollover_max,
        "rollover_step": s.rollover_step,
        "rollover_near_max": s.rollover_near_max,
        "rollover_near_zero": s.rollover_near_zero,
        "points": points,
    }))
}

#[pg_extern(stable, parallel_safe, name = "explain")]
fn explain_series(s: series_state) -> JsonB {
    if s.v != 1 {
        error!("yunbao: unsupported series_state version {}", s.v);
    }
    let n = s.ts.len();
    if n == 0 || s.vals.len() != n || s.ts.windows(2).any(|w| w[0] >= w[1]) {
        error!("yunbao: invalid series_state (ts must be strictly increasing and match vals)");
    }
    let points: Vec<Value> = (0..n).map(|i| json!({"ts": t(s.ts[i]), "val": s.vals[i]})).collect();
    JsonB(json!({
        "type": "series_state",
        "timezone": "UTC",
        "v": s.v,
        "n": n,
        "first_ts": t(s.ts[0]),
        "last_ts": t(s.ts[n - 1]),
        "span_seconds": (s.ts[n - 1] - s.ts[0]) as f64 / 1e6,
        "points": points,
    }))
}

#[pg_extern(stable, parallel_safe, name = "explain")]
fn explain_state(s: state_state) -> JsonB {
    validate_state(&s);
    let n = s.ts.len();
    let points: Vec<Value> = (0..n).map(|i| json!({"ts": t(s.ts[i]), "state": s.states[i]})).collect();
    JsonB(json!({
        "type": "state_state",
        "timezone": "UTC",
        "v": s.v,
        "n": n,
        "first_ts": t(s.ts[0]),
        "last_ts": t(s.ts[n - 1]),
        "span_seconds": (s.ts[n - 1] - s.ts[0]) as f64 / 1e6,
        "points": points,
    }))
}

#[pg_extern(stable, parallel_safe, name = "explain")]
fn explain_icounter(cs: icounter_state) -> JsonB {
    validate_icounter(&cs);
    JsonB(json!({
        "type": "icounter_state",
        "timezone": "UTC",
        "v": cs.v,
        "policy": cs.policy,
        "n": cs.n,
        "first_ts": t(cs.first_ts),
        "first_val": cs.first_val,
        "first_epoch": cs.first_epoch,
        "last_ts": t(cs.last_ts),
        "last_val": cs.last_val,
        "last_epoch": cs.last_epoch,
        "span_seconds": (cs.last_ts - cs.first_ts) as f64 / 1e6,
        "delta": cs.delta.to_string(),
        "drops": cs.drops,
        "epoch_changes": cs.epoch_changes,
        "bucket_start": ot(cs.bucket_start),
        "bucket_end": ot(cs.bucket_end),
        "skipped_gaps": cs.skipped_gaps,
        "rollover_count": cs.rollover_count,
        "rollover_max": cs.rollover_max,
        "rollover_step": cs.rollover_step,
        "rollover_near_max": cs.rollover_near_max,
        "rollover_near_zero": cs.rollover_near_zero,
    }))
}
