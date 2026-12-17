//! counter_agg: cumulative counters with a selectable reset policy and optional epoch
//! (meter serial / segment) for replacement-aware accounting. See DESIGN.md 8.1, 15.3, 15.4.
use crate::points::*;
use pgrx::datum::Range;
use pgrx::prelude::*;
use pgrx::{pg_sys, Internal, PgMemoryContexts};
use serde::{Deserialize, Serialize};

/// v0.3: version 2 adds bucket_start / bucket_end / skipped_gaps. Version 1 is still readable.
pub const STATE_VERSION: u32 = 3;

/// Public, versioned counter summary. Text form is JSON (see DESIGN.md section 9 and 15.4).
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
    #[serde(default)]
    pub bucket_start: Option<i64>,
    #[serde(default)]
    pub bucket_end: Option<i64>,
    #[serde(default)]
    pub skipped_gaps: i64,
    #[serde(default)]
    pub rollover_count: i64,
    #[serde(default)]
    pub rollover_max: Option<f64>,
    #[serde(default)]
    pub rollover_step: Option<f64>,
    #[serde(default)]
    pub rollover_near_max: Option<f64>,
    #[serde(default)]
    pub rollover_near_zero: Option<f64>,
}

fn rollover_of(cs: &counter_state) -> Option<Rollover> {
    cs.rollover_max.map(|max| Rollover {
        max,
        step: cs.rollover_step.unwrap_or(1.0),
        near_max: cs.rollover_near_max.unwrap_or(0.0),
        near_zero: cs.rollover_near_zero.unwrap_or(0.0),
    })
}

fn same_rollover(a: &counter_state, b: &counter_state) -> bool {
    a.rollover_max == b.rollover_max
        && a.rollover_step == b.rollover_step
        && a.rollover_near_max == b.rollover_near_max
        && a.rollover_near_zero == b.rollover_near_zero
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
    } else if let Some(r) = rollover_of(cs) {
        if is_rollover(pv, cv, r) {
            cs.delta += rollover_usage(pv, cv, r);
            cs.rollover_count += 1;
            return;
        }
        cs.drops += 1;
        if policy == POLICY_RESET {
            cs.delta += cv;
        }
    } else {
        cs.drops += 1;
        if policy == POLICY_RESET {
            cs.delta += cv;
        }
    }
}

pub fn summarize(pts: &[Pt], policy: u8, bucket: Option<(i64, i64)>, rollover: Option<Rollover>) -> Option<counter_state> {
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
    if let Some((bs, be)) = bucket {
        if f.ts < bs || l.ts > be {
            let bad = if f.ts < bs { f.ts } else { l.ts };
            error!(
                "yunbao: reading at {} is outside its bucket [{}, {}) (readings must satisfy bucket_start <= ts <= bucket_end)",
                ts_plain(bad), ts_plain(bs), ts_plain(be)
            );
        }
    }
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
        bucket_start: bucket.map(|b| b.0),
        bucket_end: bucket.map(|b| b.1),
        skipped_gaps: 0,
        rollover_count: 0,
        rollover_max: rollover.map(|r| r.max),
        rollover_step: rollover.map(|r| r.step),
        rollover_near_max: rollover.map(|r| r.near_max),
        rollover_near_zero: rollover.map(|r| r.near_zero),
    };
    if let Some(r) = rollover {
        for x in p {
            check_rollover_reading(x.v, Some(r), x.ts);
        }
    }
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

/// counter_agg(ts, value, policy, epoch, bucket tstzrange) (D6).
#[pg_extern(immutable, parallel_safe)]
fn yb_counter_trans_peb(
    state: Option<Internal>,
    ts: Option<TimestampWithTimeZone>,
    value: Option<f64>,
    policy: Option<&str>,
    epoch: Option<i64>,
    bucket: Option<Range<TimestampWithTimeZone>>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    let pol = Some(policy.map(parse_policy).unwrap_or(POLICY_RESET));
    let ex = Extra { bucket: bucket.as_ref().map(|r| bucket_bounds(r, "bucket")), ..Extra::default() };
    unsafe { push_ex(state, fcinfo, "counter_agg", ts, value, epoch, pol, None, None, ex) }
}

/// counter_agg(..., rollover_max, rollover_step, rollover_near_max, rollover_near_zero).
#[pg_extern(immutable, parallel_safe)]
#[allow(clippy::too_many_arguments)]
fn yb_counter_trans_roll(
    state: Option<Internal>,
    ts: Option<TimestampWithTimeZone>,
    value: Option<f64>,
    policy: Option<&str>,
    epoch: Option<i64>,
    bucket: Option<Range<TimestampWithTimeZone>>,
    rollover_max: Option<f64>,
    rollover_step: Option<f64>,
    rollover_near_max: Option<f64>,
    rollover_near_zero: Option<f64>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    let pol = Some(policy.map(parse_policy).unwrap_or(POLICY_RESET));
    let ex = Extra {
        bucket: bucket.as_ref().map(|r| bucket_bounds(r, "bucket")),
        rollover: parse_rollover(rollover_max, rollover_step, rollover_near_max, rollover_near_zero),
        ..Extra::default()
    };
    unsafe { push_ex(state, fcinfo, "counter_agg", ts, value, epoch, pol, None, None, ex) }
}

#[pg_extern(immutable, parallel_safe)]
fn yb_counter_final(state: Option<Internal>) -> Option<counter_state> {
    let st = state?;
    let s = unsafe { st.get::<PointsState>() }?;
    summarize(&s.pts, s.policy.unwrap_or(POLICY_RESET), s.bucket, s.rollover)
}

// ---- rollup -----------------------------------------------------------------
pub const OVERLAP_ERROR: u8 = 1;
pub const OVERLAP_SKIP_IDENTICAL: u8 = 2;
pub const GAP_ERROR: u8 = 1;
pub const GAP_BRIDGE: u8 = 2;
pub const GAP_SKIP: u8 = 3;

#[derive(Clone, Default, Serialize, Deserialize)]
struct RollupState {
    items: Vec<counter_state>,
    #[serde(default)]
    on_overlap: Option<u8>,
    #[serde(default)]
    gap: Option<u8>,
}

pub fn parse_on_overlap(s: Option<&str>) -> u8 {
    match s.map(|x| x.trim().to_ascii_lowercase()) {
        None => OVERLAP_ERROR,
        Some(x) if x == "error" => OVERLAP_ERROR,
        Some(x) if x == "skip_identical" => OVERLAP_SKIP_IDENTICAL,
        Some(x) => crate::points::error_hint(
            format!("yunbao: unknown on_overlap \"{x}\" (expected 'error' or 'skip_identical')"),
            "Use on_overlap 'error' or 'skip_identical'.",
        ),
    }
}

pub fn parse_gap(s: Option<&str>) -> u8 {
    match s.map(|x| x.trim().to_ascii_lowercase()) {
        None => GAP_ERROR,
        Some(x) if x == "error" => GAP_ERROR,
        Some(x) if x == "bridge" => GAP_BRIDGE,
        Some(x) if x == "skip" => GAP_SKIP,
        Some(x) => crate::points::error_hint(
            format!("yunbao: unknown gap mode \"{x}\" (expected 'error', 'bridge' or 'skip')"),
            "Use gap 'error', 'bridge' or 'skip'.",
        ),
    }
}

pub fn validate(cs: &counter_state) -> u8 {
    if cs.v != 1 && cs.v != 2 && cs.v != STATE_VERSION {
        error!("yunbao: unsupported counter_state version {} (this build reads versions 1, 2 and {})", cs.v, STATE_VERSION);
    }
    if cs.n < 1 || cs.first_ts > cs.last_ts {
        error!("yunbao: invalid counter_state (n={}, first_ts > last_ts?)", cs.n);
    }
    match (cs.bucket_start, cs.bucket_end) {
        (None, None) => {}
        (Some(a), Some(b)) if a < b && a <= cs.first_ts && cs.last_ts <= b => {}
        _ => error!("yunbao: invalid counter_state bucket (need bucket_start < bucket_end and readings inside)"),
    }
    parse_policy(&cs.policy)
}

/// Human-readable description of one state for error messages.
fn describe(cs: &counter_state) -> String {
    match (cs.bucket_start, cs.bucket_end) {
        (Some(a), Some(b)) => format!("readings [{}, {}] in bucket [{}, {})", ts_plain(cs.first_ts), ts_plain(cs.last_ts), ts_plain(a), ts_plain(b)),
        _ => format!("readings [{}, {}]", ts_plain(cs.first_ts), ts_plain(cs.last_ts)),
    }
}

#[pg_extern(immutable, parallel_safe)]
fn yb_counter_rollup_trans(
    state: Option<Internal>,
    cs: Option<counter_state>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    unsafe { rollup_push(state, cs, None, None, fcinfo) }
}

/// rollup(counter_state, on_overlap text, gap text) (D5, D6).
#[pg_extern(immutable, parallel_safe)]
fn yb_counter_rollup_trans2(
    state: Option<Internal>,
    cs: Option<counter_state>,
    on_overlap: Option<&str>,
    gap: Option<&str>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    let o = Some(parse_on_overlap(on_overlap));
    let g = Some(parse_gap(gap));
    unsafe { rollup_push(state, cs, o, g, fcinfo) }
}

unsafe fn rollup_push(
    state: Option<Internal>,
    cs: Option<counter_state>,
    o: Option<u8>,
    g: Option<u8>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    let ctx = agg_context(fcinfo, "rollup");
    let mut st = state.unwrap_or_default();
    let Some(cs) = cs else { return st };
    validate(&cs);
    let mut mc = PgMemoryContexts::For(ctx);
    mc.switch_to(|_| {
        let s = st.get_or_insert_default::<RollupState>();
        set_once(&mut s.on_overlap, o, "on_overlap");
        set_once(&mut s.gap, g, "gap");
        s.items.push(cs)
    });
    st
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
                set_once(&mut s.on_overlap, bs.on_overlap, "on_overlap");
                set_once(&mut s.gap, bs.gap, "gap");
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

/// Join states in time order. See DESIGN.md 8.1 (step rule), 15.3 (overlap), 15.4 (bucket ranges, gap modes).
pub fn fold(items: &[counter_state], on_overlap: u8, gap: u8) -> Option<counter_state> {
    let mut v = items.to_vec();
    v.sort_by(|a, b| {
        a.bucket_start
            .unwrap_or(a.first_ts)
            .cmp(&b.bucket_start.unwrap_or(b.first_ts))
            .then(a.first_ts.cmp(&b.first_ts))
            .then(a.last_ts.cmp(&b.last_ts))
    });
    let mut it = v.into_iter();
    let first = it.next()?;
    let policy = validate(&first);
    let mut acc = first.clone();
    acc.v = STATE_VERSION;
    let mut prev = first;
    let mut all_ranges = acc.bucket_start.is_some();
    for b in it {
        validate(&b);
        if b.policy != acc.policy {
            error!("yunbao: cannot roll up counter states with different policies ({} vs {})", acc.policy, b.policy);
        }
        if !same_rollover(&acc, &b) {
            crate::points::error_hint(
                "yunbao: cannot roll up counter states with different rollover settings",
                "Build every state with the same rollover_max, rollover_step, rollover_near_max and rollover_near_zero.",
            );
        }
        if on_overlap == OVERLAP_SKIP_IDENTICAL && b == prev {
            continue; // exact duplicate (e.g. a batch rerun inserted the same state again)
        }
        let both = matches!((prev.bucket_end, b.bucket_start), (Some(_), Some(_)));
        let bucket_overlap = both && b.bucket_start.unwrap() < prev.bucket_end.unwrap();
        if acc.last_ts > b.first_ts || bucket_overlap {
            let hint = if on_overlap == OVERLAP_SKIP_IDENTICAL {
                "only exact duplicates are skipped; partial overlaps cannot be de-duplicated from compact states (use counter_series_agg + bucket_usage)"
            } else {
                "use rollup(state, 'skip_identical', NULL) if these are exact duplicates"
            };
            crate::points::error_hint(
                format!(
                    "yunbao: overlapping counter states cannot be rolled up: {} and {}; {}",
                    describe(&prev), describe(&b), hint
                ),
                if on_overlap == OVERLAP_SKIP_IDENTICAL {
                    "Only exact duplicates are skipped. Partial overlaps cannot be de-duplicated from compact states; use counter_series_agg + bucket_usage."
                } else {
                    "Use rollup(state, 'skip_identical', NULL) if these are exact duplicates. Partial overlaps cannot be de-duplicated from compact states; use counter_series_agg + bucket_usage."
                },
            );
        }
        let not_adjacent = both && prev.bucket_end.unwrap() < b.bucket_start.unwrap();
        if not_adjacent && gap == GAP_ERROR {
            let (pe, bs) = (prev.bucket_end.unwrap(), b.bucket_start.unwrap());
            crate::points::error_hint(
                format!(
                    "yunbao: counter states are not adjacent: bucket [{}, {}) is followed by bucket [{}, {}) (gap of {} s); use rollup(state, NULL, 'bridge') to count the usage inside the gap or rollup(state, NULL, 'skip') to leave it out",
                    ts_plain(prev.bucket_start.unwrap()), ts_plain(pe), ts_plain(bs), ts_plain(b.bucket_end.unwrap()),
                    (bs - pe) as f64 / 1e6
                ),
                "Use rollup(state, NULL, 'bridge') to count the usage inside the gap, or rollup(state, NULL, 'skip') to leave it out.",
            );
        }
        if not_adjacent && gap == GAP_SKIP {
            acc.n += b.n;
            acc.skipped_gaps += 1;
        } else if acc.last_ts == b.first_ts {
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
        acc.skipped_gaps += b.skipped_gaps;
        acc.rollover_count += b.rollover_count;
        acc.last_ts = b.last_ts;
        acc.last_val = b.last_val;
        acc.last_epoch = b.last_epoch;
        all_ranges = all_ranges && b.bucket_start.is_some();
        if all_ranges {
            acc.bucket_start = Some(acc.bucket_start.unwrap().min(b.bucket_start.unwrap()));
            acc.bucket_end = Some(acc.bucket_end.unwrap().max(b.bucket_end.unwrap()));
        } else {
            acc.bucket_start = None;
            acc.bucket_end = None;
        }
        prev = b;
    }
    Some(acc)
}

#[pg_extern(immutable, parallel_safe)]
fn yb_counter_rollup_final(state: Option<Internal>) -> Option<counter_state> {
    let st = state?;
    let s = unsafe { st.get::<RollupState>() }?;
    fold(&s.items, s.on_overlap.unwrap_or(OVERLAP_ERROR), s.gap.unwrap_or(GAP_ERROR))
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
/// Bucket range [bucket_start, bucket_end) of a v2 state; NULL when the state has none (D6).
#[pg_extern(immutable, parallel_safe)]
fn bucket_range(cs: counter_state) -> Option<Range<TimestampWithTimeZone>> {
    validate(&cs);
    match (cs.bucket_start, cs.bucket_end) {
        (Some(a), Some(b)) => Some(Range::new(pgrx::datum::RangeBound::Inclusive(us_ts(a)), pgrx::datum::RangeBound::Exclusive(us_ts(b)))),
        _ => None,
    }
}
/// Number of non-adjacent gaps left out by rollup(..., 'skip') (D6).
#[pg_extern(immutable, parallel_safe)]
fn skipped_gaps(cs: counter_state) -> i64 { cs.skipped_gaps }

/// Number of rollovers counted in this state. 0 when rollover is off or the state is v1/v2.
#[pg_extern(immutable, parallel_safe)]
fn rollover_count(cs: counter_state) -> i64 {
    validate(&cs);
    cs.rollover_count
}

/// Build a counter_state directly from parallel (ts[], val[]) float8 arrays.
#[pg_extern(immutable, parallel_safe, name = "counter_from_arrays")]
fn counter_from_arrays_f8(
    ts: Option<pgrx::Array<TimestampWithTimeZone>>,
    vals: Option<pgrx::Array<f64>>,
    policy: default!(Option<&str>, "'reset'"),
) -> Option<counter_state> {
    let (ts, vals) = (ts?, vals?);
    if ts.len() != vals.len() {
        crate::points::error_hint(
            format!("yunbao: counter_from_arrays array length mismatch ({} vs {})", ts.len(), vals.len()),
            "Ensure ts[] and val[] have identical length (e.g. from aligned array_agg calls).",
        );
    }
    let pol = parse_policy(policy.unwrap_or("reset"));
    let mut pts = Vec::with_capacity(ts.len());
    for (t_opt, v_opt) in ts.iter().zip(vals.iter()) {
        if let (Some(t), Some(v)) = (t_opt, v_opt) {
            if !v.is_finite() || v < 0.0 {
                crate::points::error_hint(
                    format!("yunbao: counter value ({}) must be finite and >= 0", v),
                    "Counters must be finite non-negative numbers.",
                );
            }
            pts.push(Pt { ts: ts_us(t), v, epoch: None });
        }
    }
    summarize(&pts, pol, None, None)
}
