//! Shared transition state: a buffer of points plus group-constant parameters.
//! All yunbao aggregates that need time order buffer points and sort in FINALFUNC,
//! so the result does not depend on input order or on how a parallel scan splits rows.
use pgrx::prelude::*;
use pgrx::{pg_sys, Internal, PgMemoryContexts};

pub const POLICY_RESET: u8 = 1;
pub const POLICY_IGNORE: u8 = 2;
const SER_VERSION: u8 = 1;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Pt {
    pub ts: i64,
    pub v: f64,
    pub epoch: Option<i64>,
}

#[derive(Clone, Default, Debug)]
pub struct PointsState {
    pub pts: Vec<Pt>,
    pub policy: Option<u8>,
    pub gap_us: Option<i64>,
    pub thr: Option<f64>,
}

pub unsafe fn agg_context(fcinfo: pg_sys::FunctionCallInfo, who: &str) -> pg_sys::MemoryContext {
    let mut ctx: pg_sys::MemoryContext = std::ptr::null_mut();
    if pg_sys::AggCheckCallContext(fcinfo, &mut ctx) == 0 || ctx.is_null() {
        error!("yunbao: {who} called in non-aggregate context");
    }
    ctx
}

pub fn parse_policy(p: &str) -> u8 {
    match p.trim().to_ascii_lowercase().as_str() {
        "reset" => POLICY_RESET,
        "ignore" => POLICY_IGNORE,
        other => error!("yunbao: unknown counter policy \"{other}\" (expected 'reset' or 'ignore')"),
    }
}

pub fn policy_name(p: u8) -> &'static str {
    if p == POLICY_IGNORE { "ignore" } else { "reset" }
}

pub fn ts_us(ts: TimestampWithTimeZone) -> i64 {
    if !ts.is_finite() {
        error!("yunbao: infinite timestamps are not supported");
    }
    ts.into_inner()
}

pub fn us_ts(us: i64) -> TimestampWithTimeZone {
    TimestampWithTimeZone::try_from(us).unwrap_or_else(|_| error!("yunbao: timestamp out of range"))
}

pub fn ts_text(us: i64) -> String {
    serde_json::to_string(&us_ts(us)).unwrap_or_else(|_| us.to_string())
}

pub fn check_val(v: f64) -> f64 {
    if !v.is_finite() {
        error!("yunbao: value must be finite (NaN/Infinity not supported)");
    }
    v
}

pub fn interval_us(iv: &Interval, what: &str) -> i64 {
    if iv.months() != 0 {
        error!("yunbao: {what} must not contain months or years (fixed-length interval required)");
    }
    (iv.days() as i64)
        .checked_mul(86_400_000_000)
        .and_then(|d| d.checked_add(iv.micros()))
        .unwrap_or_else(|| error!("yunbao: {what} out of range"))
}

pub fn set_once<T: PartialEq + Copy + std::fmt::Debug>(slot: &mut Option<T>, v: Option<T>, what: &str) {
    if let Some(v) = v {
        match slot {
            None => *slot = Some(v),
            Some(old) if *old == v => {}
            Some(old) => error!("yunbao: {what} must be the same for all rows of a group ({old:?} vs {v:?})"),
        }
    }
}

#[allow(clippy::too_many_arguments)]
pub unsafe fn push(
    state: Option<Internal>,
    fcinfo: pg_sys::FunctionCallInfo,
    who: &str,
    ts: Option<TimestampWithTimeZone>,
    v: Option<f64>,
    epoch: Option<i64>,
    policy: Option<u8>,
    gap_us: Option<i64>,
    thr: Option<f64>,
) -> Internal {
    let ctx = agg_context(fcinfo, who);
    let mut st = state.unwrap_or_default();
    let (ts, v) = match (ts, v) {
        (Some(t), Some(v)) => (ts_us(t), check_val(v)),
        _ => return st,
    };
    let mut mc = PgMemoryContexts::For(ctx);
    mc.switch_to(|_| {
        let s = st.get_or_insert_default::<PointsState>();
        set_once(&mut s.policy, policy, "policy");
        set_once(&mut s.gap_us, gap_us, "max_gap");
        set_once(&mut s.thr, thr, "spike_threshold");
        s.pts.push(Pt { ts, v, epoch });
    });
    st
}

#[pg_extern(immutable, parallel_safe)]
fn yb_points_trans(
    state: Option<Internal>,
    ts: Option<TimestampWithTimeZone>,
    value: Option<f64>,
    fcinfo: pg_sys::FunctionCallInfo,
) -> Internal {
    unsafe { push(state, fcinfo, "yb_points_trans", ts, value, None, None, None, None) }
}

#[pg_extern(immutable, parallel_safe)]
fn yb_points_combine(a: Option<Internal>, b: Option<Internal>, fcinfo: pg_sys::FunctionCallInfo) -> Internal {
    unsafe {
        let ctx = agg_context(fcinfo, "yb_points_combine");
        let mut a = a.unwrap_or_default();
        let b = b.unwrap_or_default();
        let bs = match b.get::<PointsState>() {
            Some(bs) => bs.clone(),
            None => return a,
        };
        let mut mc = PgMemoryContexts::For(ctx);
        mc.switch_to(|_| {
            if let Some(s) = a.get_mut::<PointsState>() {
                set_once(&mut s.policy, bs.policy, "policy");
                set_once(&mut s.gap_us, bs.gap_us, "max_gap");
                set_once(&mut s.thr, bs.thr, "spike_threshold");
                s.pts.extend_from_slice(&bs.pts);
                return;
            }
            a.insert(bs);
        });
        a
    }
}

pub fn encode(s: &PointsState) -> Vec<u8> {
    let mut o = Vec::with_capacity(28 + s.pts.len() * 25);
    o.push(SER_VERSION);
    o.push(s.policy.unwrap_or(0));
    o.push(s.gap_us.is_some() as u8);
    o.extend(s.gap_us.unwrap_or(0).to_le_bytes());
    o.push(s.thr.is_some() as u8);
    o.extend(s.thr.unwrap_or(0.0).to_le_bytes());
    o.extend((s.pts.len() as u64).to_le_bytes());
    for p in &s.pts {
        o.extend(p.ts.to_le_bytes());
        o.extend(p.v.to_le_bytes());
        o.push(p.epoch.is_some() as u8);
        o.extend(p.epoch.unwrap_or(0).to_le_bytes());
    }
    o
}

struct Cur<'a> {
    b: &'a [u8],
    i: usize,
}
impl<'a> Cur<'a> {
    fn take(&mut self, n: usize) -> &'a [u8] {
        if self.i + n > self.b.len() {
            error!("yunbao: corrupt serialized state (truncated)");
        }
        let s = &self.b[self.i..self.i + n];
        self.i += n;
        s
    }
    fn u8(&mut self) -> u8 { self.take(1)[0] }
    fn i64(&mut self) -> i64 { i64::from_le_bytes(self.take(8).try_into().unwrap()) }
    fn f64(&mut self) -> f64 { f64::from_le_bytes(self.take(8).try_into().unwrap()) }
    fn u64(&mut self) -> u64 { u64::from_le_bytes(self.take(8).try_into().unwrap()) }
}

pub fn decode(b: &[u8]) -> PointsState {
    let mut c = Cur { b, i: 0 };
    let ver = c.u8();
    if ver != SER_VERSION {
        error!("yunbao: unsupported serialized state version {ver}");
    }
    let pol = c.u8();
    let has_gap = c.u8() == 1;
    let gap = c.i64();
    let has_thr = c.u8() == 1;
    let thr = c.f64();
    let n = c.u64() as usize;
    if n.checked_mul(25).map_or(true, |need| need > b.len()) {
        error!("yunbao: corrupt serialized state (bad length)");
    }
    let mut pts = Vec::with_capacity(n);
    for _ in 0..n {
        let ts = c.i64();
        let v = c.f64();
        let he = c.u8() == 1;
        let e = c.i64();
        pts.push(Pt { ts, v, epoch: if he { Some(e) } else { None } });
    }
    PointsState {
        pts,
        policy: if pol == 0 { None } else { Some(pol) },
        gap_us: if has_gap { Some(gap) } else { None },
        thr: if has_thr { Some(thr) } else { None },
    }
}

#[pg_extern(immutable, parallel_safe, strict)]
fn yb_points_serial(state: Internal) -> Vec<u8> {
    let s = unsafe { state.get::<PointsState>() }.cloned().unwrap_or_default();
    encode(&s)
}

#[pg_extern(immutable, parallel_safe, strict)]
fn yb_points_deserial(bytes: &[u8], _dummy: Internal) -> Internal {
    Internal::new(decode(bytes))
}

pub struct Sorted {
    pub pts: Vec<Pt>,
    pub duplicates: i64,
    pub conflicts: i64,
}

/// Sort by (ts, value, epoch); collapse exact duplicates; same ts with different
/// value/epoch is an ERROR when conflict_is_error, otherwise counted and the first kept.
pub fn sort_dedup(input: &[Pt], conflict_is_error: bool) -> Sorted {
    let mut v = input.to_vec();
    v.sort_by(|a, b| a.ts.cmp(&b.ts).then(a.v.total_cmp(&b.v)).then(a.epoch.cmp(&b.epoch)));
    let mut out: Vec<Pt> = Vec::with_capacity(v.len());
    let (mut d, mut c) = (0i64, 0i64);
    for p in v {
        if let Some(last) = out.last() {
            if last.ts == p.ts {
                if last.v == p.v && last.epoch == p.epoch {
                    d += 1;
                } else {
                    if conflict_is_error {
                        error!(
                            "yunbao: duplicate timestamp {} with different values or epochs ({} vs {})",
                            ts_text(p.ts), last.v, p.v
                        );
                    }
                    c += 1;
                }
                continue;
            }
        }
        out.push(p);
    }
    Sorted { pts: out, duplicates: d, conflicts: c }
}
