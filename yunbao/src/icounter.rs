//! Exact 64-bit / 32-bit integer counter_agg -> icounter_state (i128 delta).
//! Eliminates float8 2^53 precision loss for 64-bit NIC / pg_stat_* counters.
use crate::points::{agg_context, error_hint, ts_us, us_ts};
use pgrx::prelude::*;
use pgrx::datum::{Range, RangeBound};
use pgrx::{AnyNumeric, Internal, PgMemoryContexts};
use serde::{Deserialize, Serialize};
use std::str::FromStr;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct IRollover {
    pub max: i64,
    pub step: i64,
    pub near_max: i64,
    pub near_zero: i64,
}

#[allow(non_camel_case_types)]
#[derive(PostgresType, Serialize, Deserialize, Clone, Debug)]
pub struct icounter_state {
    pub v: u32,
    pub policy: String,
    pub n: i64,
    pub first_ts: i64,
    pub first_val: i64,
    pub first_epoch: Option<i64>,
    pub last_ts: i64,
    pub last_val: i64,
    pub last_epoch: Option<i64>,
    pub delta: i128,
    pub drops: i64,
    pub epoch_changes: i64,
    pub bucket_start: Option<i64>,
    pub bucket_end: Option<i64>,
    pub skipped_gaps: i64,
    pub rollover_count: i64,
    pub rollover_max: Option<i64>,
    pub rollover_step: Option<i64>,
    pub rollover_near_max: Option<i64>,
    pub rollover_near_zero: Option<i64>,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
struct IPt {
    ts: i64,
    v: i64,
    epoch: Option<i64>,
}

#[derive(Default, Clone, Serialize, Deserialize)]
struct IAcc {
    policy: Option<u8>, // 0 = reset, 1 = ignore
    bucket: Option<(i64, i64)>,
    rollover: Option<IRollover>,
    pts: Vec<IPt>,
}

#[derive(Default, Clone, Serialize, Deserialize)]
struct IRollupAcc {
    on_overlap: Option<u8>, // 0 = error, 1 = skip_identical
    gap: Option<u8>,        // 0 = error, 1 = skip, 2 = bridge
    items: Vec<icounter_state>,
}

pub fn validate_icounter(cs: &icounter_state) {
    if cs.v != 1 {
        error!("yunbao: unsupported icounter_state version {}", cs.v);
    }
    if cs.n <= 0 || cs.last_ts < cs.first_ts {
        error!("yunbao: invalid icounter_state");
    }
}

fn parse_policy(p: &str) -> u8 {
    match p {
        "reset" => 0,
        "ignore" => 1,
        _ => error_hint(
            format!("yunbao: unknown counter policy '{}'", p),
            "Use 'reset' or 'ignore'.",
        ),
    }
}

fn parse_bucket(b: Range<TimestampWithTimeZone>) -> (i64, i64) {
    let lo = match b.lower() {
        Some(RangeBound::Inclusive(t)) => ts_us(*t),
        _ => error_hint(
            "yunbao: bucket must be a finite [start, end) tstzrange".to_string(),
            "Pass tstzrange(start, end, '[)'), e.g. yunbao.time_bucket_range('1 hour', ts).",
        ),
    };
    let hi = match b.upper() {
        Some(RangeBound::Exclusive(t)) => ts_us(*t),
        _ => error_hint(
            "yunbao: bucket must be a finite [start, end) tstzrange".to_string(),
            "Pass tstzrange(start, end, '[)'), e.g. yunbao.time_bucket_range('1 hour', ts).",
        ),
    };
    if hi <= lo {
        error_hint(
            "yunbao: bucket upper bound must be > lower bound".to_string(),
            "Pass a non-empty [start, end) tstzrange.",
        );
    }
    (lo, hi)
}

fn parse_irollover(max: i64, step: i64, near_max: i64, near_zero: i64) -> IRollover {
    if max <= 0 || step <= 0 || near_max < 0 || near_zero < 0 {
        error_hint(
            "yunbao: rollover_max and rollover_step must be > 0; near_max and near_zero must be >= 0".to_string(),
            "Example for 32-bit unsigned wrap: rollover_max => 4294967295, rollover_step => 1, near_max => 100000, near_zero => 100000.",
        );
    }
    if near_max > max || near_zero > max {
        error_hint(
            "yunbao: rollover_near_max and rollover_near_zero must be <= rollover_max".to_string(),
            "Choose wrap detection windows smaller than rollover_max.",
        );
    }
    IRollover { max, step, near_max, near_zero }
}

fn set_once_eq<T: PartialEq + Copy>(slot: &mut Option<T>, val: Option<T>, name: &str) {
    if let Some(v) = val {
        if let Some(prev) = *slot {
            if prev != v {
                error!("yunbao: {} must be constant within one aggregate group", name);
            }
        } else {
            *slot = Some(v);
        }
    }
}

unsafe fn ipush(
    state: Option<Internal>,
    fcinfo: pg_sys::FunctionCallInfo,
    who: &str,
    ts: Option<TimestampWithTimeZone>,
    val: Option<i64>,
    policy: Option<&str>,
    epoch: Option<i64>,
    bucket: Option<Range<TimestampWithTimeZone>>,
    rollover: Option<IRollover>,
) -> Internal {
    let ctx = agg_context(fcinfo, who);
    let mut st = state.unwrap_or_default();
    let pol = policy.map(parse_policy);
    let bkt = bucket.map(parse_bucket);
    let mut mc = PgMemoryContexts::For(ctx);
    mc.switch_to(|_| {
        if st.get::<IAcc>().is_none() {
            st.insert(IAcc::default());
        }
        let acc = st.get_mut::<IAcc>().unwrap();
        set_once_eq(&mut acc.policy, pol, "policy");
        set_once_eq(&mut acc.bucket, bkt, "bucket");
        set_once_eq(&mut acc.rollover, rollover, "rollover");
        if let (Some(t), Some(v)) = (ts, val) {
            if v < 0 {
                error_hint(
                    format!("yunbao: integer counter value ({}) must be >= 0", v),
                    "Counters must be non-negative integers.",
                );
            }
            acc.pts.push(IPt { ts: ts_us(t), v, epoch });
        }
    });
    st
}

// --- bigint transition functions ---
#[pg_extern(immutable, parallel_safe)]
fn yb_icounter_trans(st: Option<Internal>, ts: Option<TimestampWithTimeZone>, v: Option<i64>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe { ipush(st, fc, "yb_icounter_trans", ts, v, None, None, None, None) }
}
#[pg_extern(immutable, parallel_safe)]
fn yb_icounter_trans_p(st: Option<Internal>, ts: Option<TimestampWithTimeZone>, v: Option<i64>, p: Option<&str>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe { ipush(st, fc, "yb_icounter_trans_p", ts, v, p, None, None, None) }
}
#[pg_extern(immutable, parallel_safe)]
fn yb_icounter_trans_pe(st: Option<Internal>, ts: Option<TimestampWithTimeZone>, v: Option<i64>, p: Option<&str>, ep: Option<i64>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe { ipush(st, fc, "yb_icounter_trans_pe", ts, v, p, ep, None, None) }
}
#[pg_extern(immutable, parallel_safe)]
fn yb_icounter_trans_peb(st: Option<Internal>, ts: Option<TimestampWithTimeZone>, v: Option<i64>, p: Option<&str>, ep: Option<i64>, b: Option<Range<TimestampWithTimeZone>>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe { ipush(st, fc, "yb_icounter_trans_peb", ts, v, p, ep, b, None) }
}
#[pg_extern(immutable, parallel_safe)]
fn yb_icounter_trans_roll(
    st: Option<Internal>,
    ts: Option<TimestampWithTimeZone>,
    v: Option<i64>,
    p: Option<&str>,
    ep: Option<i64>,
    b: Option<Range<TimestampWithTimeZone>>,
    rmax: Option<i64>,
    rstep: Option<i64>,
    rnm: Option<i64>,
    rnz: Option<i64>,
    fc: pg_sys::FunctionCallInfo,
) -> Internal {
    let r = match (rmax, rstep, rnm, rnz) {
        (None, None, None, None) => None,
        (Some(m), Some(s), Some(nm), Some(nz)) => Some(parse_irollover(m, s, nm, nz)),
        _ => error_hint(
            "yunbao: all four rollover parameters (max, step, near_max, near_zero) must be either all provided or all NULL".to_string(),
            "Pass rollover_max, rollover_step, rollover_near_max, and rollover_near_zero together.",
        ),
    };
    unsafe { ipush(st, fc, "yb_icounter_trans_roll", ts, v, p, ep, b, r) }
}

// --- int4 transition functions (avoid PG preferred-type float8 ambiguity) ---
#[pg_extern(immutable, parallel_safe)]
fn yb_i4counter_trans(st: Option<Internal>, ts: Option<TimestampWithTimeZone>, v: Option<i32>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe { ipush(st, fc, "yb_i4counter_trans", ts, v.map(i64::from), None, None, None, None) }
}
#[pg_extern(immutable, parallel_safe)]
fn yb_i4counter_trans_p(st: Option<Internal>, ts: Option<TimestampWithTimeZone>, v: Option<i32>, p: Option<&str>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe { ipush(st, fc, "yb_i4counter_trans_p", ts, v.map(i64::from), p, None, None, None) }
}
#[pg_extern(immutable, parallel_safe)]
fn yb_i4counter_trans_pe(st: Option<Internal>, ts: Option<TimestampWithTimeZone>, v: Option<i32>, p: Option<&str>, ep: Option<i64>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe { ipush(st, fc, "yb_i4counter_trans_pe", ts, v.map(i64::from), p, ep, None, None) }
}
#[pg_extern(immutable, parallel_safe)]
fn yb_i4counter_trans_peb(st: Option<Internal>, ts: Option<TimestampWithTimeZone>, v: Option<i32>, p: Option<&str>, ep: Option<i64>, b: Option<Range<TimestampWithTimeZone>>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe { ipush(st, fc, "yb_i4counter_trans_peb", ts, v.map(i64::from), p, ep, b, None) }
}

#[pg_extern(immutable, parallel_safe)]
fn yb_icounter_combine(a: Option<Internal>, b: Option<Internal>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe {
        let ctx = agg_context(fc, "yb_icounter_combine");
        let mut a = a.unwrap_or_default();
        let b = b.unwrap_or_default();
        let bs = match b.get::<IAcc>() {
            Some(bs) => bs.clone(),
            None => return a,
        };
        let mut mc = PgMemoryContexts::For(ctx);
        mc.switch_to(|_| {
            if let Some(acc) = a.get_mut::<IAcc>() {
                set_once_eq(&mut acc.policy, bs.policy, "policy");
                set_once_eq(&mut acc.bucket, bs.bucket, "bucket");
                set_once_eq(&mut acc.rollover, bs.rollover, "rollover");
                acc.pts.extend_from_slice(&bs.pts);
            } else {
                a.insert(bs);
            }
        });
        a
    }
}

#[pg_extern(immutable, parallel_safe, strict)]
fn yb_icounter_serial(state: Internal) -> Vec<u8> {
    let s = unsafe { state.get::<IAcc>() }.cloned().unwrap_or_default();
    serde_json::to_vec(&s).unwrap_or_else(|e| error!("yunbao: icounter serialize failed: {}", e))
}

#[pg_extern(immutable, parallel_safe, strict)]
fn yb_icounter_deserial(bytes: &[u8], _dummy: Internal) -> Internal {
    let acc: IAcc = serde_json::from_slice(bytes)
        .unwrap_or_else(|e| error!("yunbao: icounter deserialize failed: {}", e));
    Internal::new(acc)
}

fn istep(cs: &mut icounter_state, policy: u8, pv: i64, pe: Option<i64>, cv: i64, ce: Option<i64>) {
    if pe != ce {
        cs.epoch_changes += 1;
        return;
    }
    if cv >= pv {
        cs.delta += (cv as i128) - (pv as i128);
        return;
    }
    // cv < pv: check rollover first
    if let (Some(rmax), Some(rstep), Some(rnm), Some(rnz)) =
        (cs.rollover_max, cs.rollover_step, cs.rollover_near_max, cs.rollover_near_zero)
    {
        let pv128 = pv as i128;
        let cv128 = cv as i128;
        let rmax128 = rmax as i128;
        let rstep128 = rstep as i128;
        if pv128 <= rmax128 && pv128 >= rmax128 - (rnm as i128) && cv128 <= (rnz as i128) {
            cs.delta += (rmax128 - pv128) + rstep128 + cv128;
            cs.rollover_count += 1;
            return;
        }
    }
    cs.drops += 1;
    if policy == 0 {
        cs.delta += cv as i128;
    }
}

#[pg_extern(immutable, parallel_safe)]
fn yb_icounter_final(state: Option<Internal>) -> Option<icounter_state> {
    let st = state?;
    let acc = unsafe { st.get::<IAcc>() }?;
    if acc.pts.is_empty() {
        return None;
    }
    let pol = acc.policy.unwrap_or(0);
    let mut v = acc.pts.clone();
    v.sort_by(|a, b| a.ts.cmp(&b.ts).then(a.v.cmp(&b.v)).then(a.epoch.cmp(&b.epoch)));
    let mut pts: Vec<IPt> = Vec::with_capacity(v.len());
    for p in v {
        if let Some(last) = pts.last() {
            if last.ts == p.ts {
                if last.v == p.v && last.epoch == p.epoch {
                    continue;
                }
                error_hint(
                    format!(
                        "yunbao: duplicate timestamp {} with different values or epochs ({} vs {})",
                        us_ts(p.ts).to_iso_string_with_timezone("UTC").unwrap_or_default(),
                        last.v,
                        p.v
                    ),
                    "Deduplicate conflicting readings at the same timestamp before calling counter_agg.",
                );
            }
        }
        pts.push(p);
    }
    let first = pts[0];
    let last = *pts.last().unwrap();
    let (bs, be) = match acc.bucket {
        Some((a, b)) => (Some(a), Some(b)),
        None => (None, None),
    };
    let mut cs = icounter_state {
        v: 1,
        policy: if pol == 0 { "reset".to_string() } else { "ignore".to_string() },
        n: pts.len() as i64,
        first_ts: first.ts,
        first_val: first.v,
        first_epoch: first.epoch,
        last_ts: last.ts,
        last_val: last.v,
        last_epoch: last.epoch,
        delta: 0,
        drops: 0,
        epoch_changes: 0,
        bucket_start: bs,
        bucket_end: be,
        skipped_gaps: 0,
        rollover_count: 0,
        rollover_max: acc.rollover.map(|r| r.max),
        rollover_step: acc.rollover.map(|r| r.step),
        rollover_near_max: acc.rollover.map(|r| r.near_max),
        rollover_near_zero: acc.rollover.map(|r| r.near_zero),
    };
    for i in 1..pts.len() {
        istep(&mut cs, pol, pts[i - 1].v, pts[i - 1].epoch, pts[i].v, pts[i].epoch);
    }
    Some(cs)
}

// --- rollup(icounter_state) ---
fn parse_overlap(s: &str) -> u8 {
    match s {
        "error" => 0,
        "skip_identical" => 1,
        _ => error_hint(
            format!("yunbao: unknown on_overlap '{}'", s),
            "Use 'error' or 'skip_identical'.",
        ),
    }
}
fn parse_gap_mode(s: &str) -> u8 {
    match s {
        "error" => 0,
        "skip" => 1,
        "bridge" => 2,
        _ => error_hint(
            format!("yunbao: unknown gap '{}'", s),
            "Use 'error', 'skip', or 'bridge'.",
        ),
    }
}

unsafe fn irollup_push(
    state: Option<Internal>,
    cs: Option<icounter_state>,
    ov: Option<&str>,
    gm: Option<&str>,
    fc: pg_sys::FunctionCallInfo,
    who: &str,
) -> Internal {
    let ctx = agg_context(fc, who);
    let mut st = state.unwrap_or_default();
    let o = ov.map(parse_overlap);
    let g = gm.map(parse_gap_mode);
    let mut mc = PgMemoryContexts::For(ctx);
    mc.switch_to(|_| {
        if st.get::<IRollupAcc>().is_none() {
            st.insert(IRollupAcc::default());
        }
        let acc = st.get_mut::<IRollupAcc>().unwrap();
        set_once_eq(&mut acc.on_overlap, o, "on_overlap");
        set_once_eq(&mut acc.gap, g, "gap");
        if let Some(c) = cs {
            validate_icounter(&c);
            acc.items.push(c);
        }
    });
    st
}

#[pg_extern(immutable, parallel_safe)]
fn yb_icounter_rollup_trans(st: Option<Internal>, cs: Option<icounter_state>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe { irollup_push(st, cs, None, None, fc, "yb_icounter_rollup_trans") }
}
#[pg_extern(immutable, parallel_safe)]
fn yb_icounter_rollup_trans2(st: Option<Internal>, cs: Option<icounter_state>, ov: Option<&str>, gm: Option<&str>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe { irollup_push(st, cs, ov, gm, fc, "yb_icounter_rollup_trans2") }
}
#[pg_extern(immutable, parallel_safe)]
fn yb_icounter_rollup_combine(a: Option<Internal>, b: Option<Internal>, fc: pg_sys::FunctionCallInfo) -> Internal {
    unsafe {
        let ctx = agg_context(fc, "yb_icounter_rollup_combine");
        let mut a = a.unwrap_or_default();
        let b = b.unwrap_or_default();
        let bs = match b.get::<IRollupAcc>() {
            Some(bs) => bs.clone(),
            None => return a,
        };
        let mut mc = PgMemoryContexts::For(ctx);
        mc.switch_to(|_| {
            if let Some(acc) = a.get_mut::<IRollupAcc>() {
                set_once_eq(&mut acc.on_overlap, bs.on_overlap, "on_overlap");
                set_once_eq(&mut acc.gap, bs.gap, "gap");
                acc.items.extend(bs.items);
            } else {
                a.insert(bs);
            }
        });
        a
    }
}
#[pg_extern(immutable, parallel_safe, strict)]
fn yb_icounter_rollup_serial(state: Internal) -> Vec<u8> {
    let s = unsafe { state.get::<IRollupAcc>() }.cloned().unwrap_or_default();
    serde_json::to_vec(&s).unwrap_or_else(|e| error!("yunbao: icounter rollup serialize failed: {}", e))
}
#[pg_extern(immutable, parallel_safe, strict)]
fn yb_icounter_rollup_deserial(bytes: &[u8], _dummy: Internal) -> Internal {
    let acc: IRollupAcc = serde_json::from_slice(bytes)
        .unwrap_or_else(|e| error!("yunbao: icounter rollup deserialize failed: {}", e));
    Internal::new(acc)
}

#[pg_extern(immutable, parallel_safe)]
fn yb_icounter_rollup_final(state: Option<Internal>) -> Option<icounter_state> {
    let st = state?;
    let acc = unsafe { st.get::<IRollupAcc>() }?;
    if acc.items.is_empty() {
        return None;
    }
    let ov = acc.on_overlap.unwrap_or(0);
    let gm = acc.gap.unwrap_or(0);
    let mut items = acc.items.clone();
    items.sort_by(|a, b| a.first_ts.cmp(&b.first_ts).then(a.last_ts.cmp(&b.last_ts)));

    let mut cur = items[0].clone();
    let pol = parse_policy(&cur.policy);
    for nxt in items.into_iter().skip(1) {
        if nxt.policy != cur.policy {
            error!("yunbao: rollup cannot mix different counter policies ('{}' vs '{}')", cur.policy, nxt.policy);
        }
        if (nxt.rollover_max, nxt.rollover_step, nxt.rollover_near_max, nxt.rollover_near_zero)
            != (cur.rollover_max, cur.rollover_step, cur.rollover_near_max, cur.rollover_near_zero)
        {
            error!("yunbao: rollup cannot mix different rollover settings");
        }
        // Check overlap
        if nxt.first_ts <= cur.last_ts {
            let identical = nxt.first_ts == cur.first_ts
                && nxt.last_ts == cur.last_ts
                && nxt.n == cur.n
                && nxt.delta == cur.delta
                && nxt.first_val == cur.first_val
                && nxt.last_val == cur.last_val;
            if ov == 1 && identical {
                continue;
            }
            error_hint(
                "yunbao: rollup encountered overlapping icounter_state ranges".to_string(),
                "Pass on_overlap => 'skip_identical' to drop exact duplicate batches, or deduplicate upstream.",
            );
        }
        // Check bucket adjacency if both have buckets
        let mut is_gap = false;
        if let (Some(ce), Some(ns)) = (cur.bucket_end, nxt.bucket_start) {
            if ns < ce {
                error!("yunbao: rollup encountered overlapping bucket ranges");
            }
            if ns > ce {
                is_gap = true;
            }
        }
        if is_gap {
            match gm {
                0 => error_hint(
                    "yunbao: rollup encountered non-adjacent bucket ranges".to_string(),
                    "Pass gap => 'skip' (do not bridge missing buckets) or gap => 'bridge' (bridge across the gap).",
                ),
                1 => {
                    cur.skipped_gaps += 1;
                }
                2 => {
                    { let (clv, cle) = (cur.last_val, cur.last_epoch); istep(&mut cur, pol, clv, cle, nxt.first_val, nxt.first_epoch); }
                }
                _ => unreachable!(),
            }
        } else {
            { let (clv, cle) = (cur.last_val, cur.last_epoch); istep(&mut cur, pol, clv, cle, nxt.first_val, nxt.first_epoch); }
        }
        cur.n += nxt.n;
        cur.delta += nxt.delta;
        cur.drops += nxt.drops;
        cur.epoch_changes += nxt.epoch_changes;
        cur.skipped_gaps += nxt.skipped_gaps;
        cur.rollover_count += nxt.rollover_count;
        cur.last_ts = nxt.last_ts;
        cur.last_val = nxt.last_val;
        cur.last_epoch = nxt.last_epoch;
        if cur.bucket_end.is_some() && nxt.bucket_end.is_some() {
            cur.bucket_end = nxt.bucket_end;
        } else {
            cur.bucket_start = None;
            cur.bucket_end = None;
        }
    }
    Some(cur)
}

// --- Accessors (same names overloaded on icounter_state) ---
#[pg_extern(immutable, parallel_safe, name = "delta")]
fn idelta(cs: icounter_state) -> AnyNumeric {
    validate_icounter(&cs);
    AnyNumeric::from_str(&cs.delta.to_string()).unwrap_or_else(|e| error!("yunbao: numeric conversion failed: {}", e))
}

#[pg_extern(immutable, parallel_safe, name = "rate")]
fn irate(cs: icounter_state) -> Option<f64> {
    validate_icounter(&cs);
    let dt = cs.last_ts - cs.first_ts;
    if dt <= 0 { None } else { Some((cs.delta as f64) / ((dt as f64) / 1e6)) }
}

#[pg_extern(immutable, parallel_safe, name = "drops")]
fn idrops(cs: icounter_state) -> i64 { validate_icounter(&cs); cs.drops }

#[pg_extern(immutable, parallel_safe, name = "epoch_changes")]
fn iepoch_changes(cs: icounter_state) -> i64 { validate_icounter(&cs); cs.epoch_changes }

#[pg_extern(immutable, parallel_safe, name = "num_points")]
fn inum_points(cs: icounter_state) -> i64 { validate_icounter(&cs); cs.n }

#[pg_extern(immutable, parallel_safe, name = "first_time")]
fn ifirst_time(cs: icounter_state) -> TimestampWithTimeZone { validate_icounter(&cs); us_ts(cs.first_ts) }

#[pg_extern(immutable, parallel_safe, name = "last_time")]
fn ilast_time(cs: icounter_state) -> TimestampWithTimeZone { validate_icounter(&cs); us_ts(cs.last_ts) }

#[pg_extern(immutable, parallel_safe, name = "first_val")]
fn ifirst_val(cs: icounter_state) -> i64 { validate_icounter(&cs); cs.first_val }

#[pg_extern(immutable, parallel_safe, name = "last_val")]
fn ilast_val(cs: icounter_state) -> i64 { validate_icounter(&cs); cs.last_val }

#[pg_extern(immutable, parallel_safe, name = "counter_policy")]
fn icounter_policy(cs: icounter_state) -> String { validate_icounter(&cs); cs.policy }

#[pg_extern(immutable, parallel_safe, name = "bucket_range")]
fn ibucket_range(cs: icounter_state) -> Option<Range<TimestampWithTimeZone>> {
    validate_icounter(&cs);
    match (cs.bucket_start, cs.bucket_end) {
        (Some(a), Some(b)) => Some(Range::new(RangeBound::Inclusive(us_ts(a)), RangeBound::Exclusive(us_ts(b)))),
        _ => None,
    }
}

#[pg_extern(immutable, parallel_safe, name = "skipped_gaps")]
fn iskipped_gaps(cs: icounter_state) -> i64 { validate_icounter(&cs); cs.skipped_gaps }

#[pg_extern(immutable, parallel_safe, name = "rollover_count")]
fn irollover_count(cs: icounter_state) -> i64 { validate_icounter(&cs); cs.rollover_count }

fn icounter_from_ipts(mut v: Vec<IPt>, pol: u8) -> Option<icounter_state> {
    if v.is_empty() {
        return None;
    }
    v.sort_by(|a, b| a.ts.cmp(&b.ts).then(a.v.cmp(&b.v)).then(a.epoch.cmp(&b.epoch)));
    let mut pts: Vec<IPt> = Vec::with_capacity(v.len());
    for p in v {
        if let Some(last) = pts.last() {
            if last.ts == p.ts {
                if last.v == p.v && last.epoch == p.epoch {
                    continue;
                }
                error_hint(
                    format!(
                        "yunbao: duplicate timestamp {} with different values or epochs ({} vs {})",
                        us_ts(p.ts).to_iso_string_with_timezone("UTC").unwrap_or_default(),
                        last.v,
                        p.v
                    ),
                    "Deduplicate conflicting readings at the same timestamp before calling counter_from_arrays.",
                );
            }
        }
        pts.push(p);
    }
    let first = pts[0];
    let last = *pts.last().unwrap();
    let mut cs = icounter_state {
        v: 1,
        policy: if pol == 0 { "reset".to_string() } else { "ignore".to_string() },
        n: pts.len() as i64,
        first_ts: first.ts,
        first_val: first.v,
        first_epoch: first.epoch,
        last_ts: last.ts,
        last_val: last.v,
        last_epoch: last.epoch,
        delta: 0,
        drops: 0,
        epoch_changes: 0,
        bucket_start: None,
        bucket_end: None,
        skipped_gaps: 0,
        rollover_count: 0,
        rollover_max: None,
        rollover_step: None,
        rollover_near_max: None,
        rollover_near_zero: None,
    };
    for i in 1..pts.len() {
        istep(&mut cs, pol, pts[i - 1].v, pts[i - 1].epoch, pts[i].v, pts[i].epoch);
    }
    Some(cs)
}

/// Build an exact icounter_state directly from parallel (ts[], val[]) bigint arrays.
#[pg_extern(immutable, parallel_safe, name = "counter_from_arrays")]
fn counter_from_arrays_i8(
    ts: Option<pgrx::Array<TimestampWithTimeZone>>,
    vals: Option<pgrx::Array<i64>>,
    policy: default!(Option<&str>, "'reset'"),
) -> Option<icounter_state> {
    let (ts, vals) = (ts?, vals?);
    if ts.len() != vals.len() {
        error_hint(
            format!("yunbao: counter_from_arrays array length mismatch ({} vs {})", ts.len(), vals.len()),
            "Ensure ts[] and val[] have identical length (e.g. from aligned array_agg calls).",
        );
    }
    let pol = parse_policy(policy.unwrap_or("reset"));
    let mut pts = Vec::with_capacity(ts.len());
    for (t_opt, v_opt) in ts.iter().zip(vals.iter()) {
        if let (Some(t), Some(v)) = (t_opt, v_opt) {
            if v < 0 {
                error_hint(
                    format!("yunbao: integer counter value ({}) must be >= 0", v),
                    "Counters must be non-negative integers.",
                );
            }
            pts.push(IPt { ts: ts_us(t), v, epoch: None });
        }
    }
    icounter_from_ipts(pts, pol)
}

/// Build an exact icounter_state directly from parallel (ts[], val[]) integer arrays.
#[pg_extern(immutable, parallel_safe, name = "counter_from_arrays")]
fn counter_from_arrays_i4(
    ts: Option<pgrx::Array<TimestampWithTimeZone>>,
    vals: Option<pgrx::Array<i32>>,
    policy: default!(Option<&str>, "'reset'"),
) -> Option<icounter_state> {
    let (ts, vals) = (ts?, vals?);
    if ts.len() != vals.len() {
        error_hint(
            format!("yunbao: counter_from_arrays array length mismatch ({} vs {})", ts.len(), vals.len()),
            "Ensure ts[] and val[] have identical length (e.g. from aligned array_agg calls).",
        );
    }
    let pol = parse_policy(policy.unwrap_or("reset"));
    let mut pts = Vec::with_capacity(ts.len());
    for (t_opt, v_opt) in ts.iter().zip(vals.iter()) {
        if let (Some(t), Some(v)) = (t_opt, v_opt) {
            if v < 0 {
                error_hint(
                    format!("yunbao: integer counter value ({}) must be >= 0", v),
                    "Counters must be non-negative integers.",
                );
            }
            pts.push(IPt { ts: ts_us(t), v: i64::from(v), epoch: None });
        }
    }
    icounter_from_ipts(pts, pol)
}
