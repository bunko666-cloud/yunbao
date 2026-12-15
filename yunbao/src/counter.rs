//! counter_agg: cumulative counters with a selectable reset policy and optional epoch
//! (meter serial / segment) for replacement-aware accounting. See DESIGN.md 8.1.
use crate::points::*;
use pgrx::prelude::*;
use pgrx::{pg_sys, Internal, PgMemoryContexts};
use serde::{Deserialize, Serialize};

pub const STATE_VERSION: u32 = 1;

/// Public, versioned counter summary. Text form is JSON (see DESIGN.md section 9).
#[allow(non_camel_case_types)]
#[derive(PostgresType, Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct counter_state {
    pub v: u32,
    pub policy: String,
    pub n: i64,
    pub first_ts: i64,
    pub first_val: f64,
    pub first_epoch: Option<i64>,
    pub last_ts: i64,
    pub last_val: f64,
    pub last_epoch: Option<i64>,
    pub delta: f64,
    pub drops: i64,
    pub epoch_changes: i64,
}

/// One step between consecutive points (also used between rolled-up states).
fn step(cs: &mut counter_state, policy: u8, pv: f64, pe: Option<i64>, cv: f64, ce: Option<i64>) {
    if pe != ce {
        cs.epoch_changes += 1;
        return;
    }
    let d = cv - pv;
    if d >= 0.0 {
        cs.delta += d;
    } else {
        cs.drops += 1;
        if policy == POLICY_RESET {
            cs.delta += cv;
        }
    }
}

pub fn summarize(pts: &[Pt], policy: u8) -> Option<counter_state> {
    let s = sort_dedup(pts, true);
    let p = &s.pts;
    if p.is_empty() {
        return None;
    }
    if policy == POLICY_RESET {
        if let Some(bad) = p.iter().find(|x| x.v < 0.0) {
            error!("yunbao: counter value {} at {} is negative; policy 'reset' requires values >= 0", bad.v, ts_text(bad.ts));
        }
    }
    let (f, l) = (p[0], p[p.len() - 1]);
    let mut cs = counter_state {
        v: STATE_VERSION,
        policy: policy_name(policy).to_string(),
        n: p.len() as i64,
        first_ts: f.ts,
        first_val: f.v,
        first_epoch: f.epoch,
        last_ts: l.ts,
        last_val: l.v,
        last_epoch: l.epoch,
        delta: 0.0,
        drops: 0,
        epoch_changes: 0,
    };
    for w in p.windows(2) {
        step(&mut cs, policy, w[0].v, w[0].epoch, w[1].v, w[1].epoch);
    }
    Some(cs)
}

#[pg_extern(immutable, parallel_safe)]
fn yb_counter_trans_p(
    state: Option<Internal>,
    ts: Option<TimestampWithTimeZone>,
    value: Option<f64>,
    policy: Option<&str>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    let pol = Some(policy.map(parse_policy).unwrap_or(POLICY_RESET));
    unsafe { push(state, fcinfo, "counter_agg", ts, value, None, pol, None, None) }
}

#[pg_extern(immutable, parallel_safe)]
fn yb_counter_trans_pe(
    state: Option<Internal>,
    ts: Option<TimestampWithTimeZone>,
    value: Option<f64>,
    policy: Option<&str>,
    epoch: Option<i64>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    let pol = Some(policy.map(parse_policy).unwrap_or(POLICY_RESET));
    unsafe { push(state, fcinfo, "counter_agg", ts, value, epoch, pol, None, None) }
}

#[pg_extern(immutable, parallel_safe)]
fn yb_counter_final(state: Option<Internal>) -> Option<counter_state> {
    let st = state?;
    let s = unsafe { st.get::<PointsState>() }?;
    summarize(&s.pts, s.policy.unwrap_or(POLICY_RESET))
}

// ---- rollup -----------------------------------------------------------------
#[derive(Clone, Default, Serialize, Deserialize)]
struct RollupState {
    items: Vec<counter_state>,
}

fn validate(cs: &counter_state) -> u8 {
    if cs.v != STATE_VERSION {
        error!("yunbao: unsupported counter_state version {} (this build reads version {})", cs.v, STATE_VERSION);
    }
    if cs.n < 1 || cs.first_ts > cs.last_ts {
        error!("yunbao: invalid counter_state (n={}, first_ts > last_ts?)", cs.n);
    }
    parse_policy(&cs.policy)
}

#[pg_extern(immutable, parallel_safe)]
fn yb_counter_rollup_trans(
    state: Option<Internal>,
    cs: Option<counter_state>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    unsafe {
        let ctx = agg_context(fcinfo, "rollup");
        let mut st = state.unwrap_or_default();
        let Some(cs) = cs else { return st };
        validate(&cs);
        let mut mc = PgMemoryContexts::For(ctx);
        mc.switch_to(|_| st.get_or_insert_default::<RollupState>().items.push(cs));
        st
    }
}

#[pg_extern(immutable, parallel_safe)]
fn yb_counter_rollup_combine(a: Option<Internal>, b: Option<Internal>, fcinfo: pg_sys::FunctionCallInfo) -> Internal {
    unsafe {
        let ctx = agg_context(fcinfo, "rollup combine");
        let mut a = a.unwrap_or_default();
        let b = b.unwrap_or_default();
        let bs = match b.get::<RollupState>() {
            Some(bs) => bs.clone(),
            None => return a,
        };
        let mut mc = PgMemoryContexts::For(ctx);
        mc.switch_to(|_| {
            if let Some(s) = a.get_mut::<RollupState>() {
                s.items.extend(bs.items.iter().cloned());
                return;
            }
            a.insert(bs);
        });
        a
    }
}

#[pg_extern(immutable, parallel_safe, strict)]
fn yb_counter_rollup_serial(state: Internal) -> Vec<u8> {
    let s = unsafe { state.get::<RollupState>() }.cloned().unwrap_or_default();
    serde_json::to_vec(&s).unwrap_or_else(|e| error!("yunbao: rollup serialize failed: {e}"))
}

#[pg_extern(immutable, parallel_safe, strict)]
fn yb_counter_rollup_deserial(bytes: &[u8], _dummy: Internal) -> Internal {
    let s: RollupState = serde_json::from_slice(bytes).unwrap_or_else(|e| error!("yunbao: rollup deserialize failed: {e}"));
    Internal::new(s)
}

pub fn fold(items: &[counter_state]) -> Option<counter_state> {
    let mut v = items.to_vec();
    v.sort_by(|a, b| a.first_ts.cmp(&b.first_ts).then(a.last_ts.cmp(&b.last_ts)));
    let mut it = v.into_iter();
    let mut acc = it.next()?;
    let policy = validate(&acc);
    for b in it {
        validate(&b);
        if b.policy != acc.policy {
            error!("yunbao: cannot roll up counter states with different policies ({} vs {})", acc.policy, b.policy);
        }
        if acc.last_ts > b.first_ts {
            error!(
                "yunbao: overlapping counter states cannot be rolled up (one ends at {}, the next starts at {})",
                ts_text(acc.last_ts), ts_text(b.first_ts)
            );
        }
        if acc.last_ts == b.first_ts {
            if acc.last_val == b.first_val && acc.last_epoch == b.first_epoch {
                acc.n += b.n - 1;
            } else {
                error!("yunbao: counter states share boundary {} with different values", ts_text(b.first_ts));
            }
        } else {
            let (pv, pe) = (acc.last_val, acc.last_epoch);
            step(&mut acc, policy, pv, pe, b.first_val, b.first_epoch);
            acc.n += b.n;
        }
        acc.delta += b.delta;
        acc.drops += b.drops;
        acc.epoch_changes += b.epoch_changes;
        acc.last_ts = b.last_ts;
        acc.last_val = b.last_val;
        acc.last_epoch = b.last_epoch;
    }
    Some(acc)
}

#[pg_extern(immutable, parallel_safe)]
fn yb_counter_rollup_final(state: Option<Internal>) -> Option<counter_state> {
    let st = state?;
    let s = unsafe { st.get::<RollupState>() }?;
    fold(&s.items)
}

// ---- accessors --------------------------------------------------------------
/// Total increase under the state's policy.
#[pg_extern(immutable, parallel_safe)]
fn delta(cs: counter_state) -> f64 {
    validate(&cs);
    cs.delta
}
/// delta per second over [first_time, last_time]; NULL when the span is 0.
#[pg_extern(immutable, parallel_safe)]
fn rate(cs: counter_state) -> Option<f64> {
    validate(&cs);
    let span = cs.last_ts - cs.first_ts;
    if span <= 0 { None } else { Some(cs.delta / (span as f64 / 1_000_000.0)) }
}
#[pg_extern(immutable, parallel_safe)]
fn drops(cs: counter_state) -> i64 { cs.drops }
#[pg_extern(immutable, parallel_safe)]
fn epoch_changes(cs: counter_state) -> i64 { cs.epoch_changes }
#[pg_extern(immutable, parallel_safe)]
fn num_points(cs: counter_state) -> i64 { cs.n }
#[pg_extern(immutable, parallel_safe)]
fn first_time(cs: counter_state) -> TimestampWithTimeZone { us_ts(cs.first_ts) }
#[pg_extern(immutable, parallel_safe)]
fn last_time(cs: counter_state) -> TimestampWithTimeZone { us_ts(cs.last_ts) }
#[pg_extern(immutable, parallel_safe)]
fn first_val(cs: counter_state) -> f64 { cs.first_val }
#[pg_extern(immutable, parallel_safe)]
fn last_val(cs: counter_state) -> f64 { cs.last_val }
#[pg_extern(immutable, parallel_safe)]
fn counter_policy(cs: counter_state) -> String { cs.policy }
