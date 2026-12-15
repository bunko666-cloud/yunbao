//! time_bucket_rs / time_bucket_range_rs: the Rust implementation of time_bucket (D12, DESIGN 15.8).
//! Same signature and semantics as the plpgsql reference. Time-zone offsets come only from PG itself
//! (timestamptz_zone / timestamp_zone via DirectFunctionCall); calendar and date_bin math is integer math.
//! Per call site (fn_extra, freed with the query) we keep, per zone text, a table of offset transitions over
//! a scanned range. The range grows lazily (scan once per day, binary-search each change to the microsecond).
//!   path 1: no transitions in range -> fixed offset, pure integer math
//!   path 2: transitions -> table lookup; local->UTC inside a transition's gap/overlap asks PG
//!   path 3: irregular (two transitions < 1 day apart, huge range, huge offsets) -> ask PG for every row
use pgrx::datum::{Range, RangeBound};
use pgrx::prelude::*;
use pgrx::{pg_sys, JsonB, PgMemoryContexts};
use serde_json::json;
use std::collections::HashMap;
use std::ffi::{CStr, CString};

pub const DAY: i64 = 86_400_000_000;
const MARGIN: i64 = 3 * DAY;
const EXTEND: i64 = 400 * DAY;
const MAX_SPAN: i64 = 200 * 366 * DAY;
// PG's valid timestamp range (MIN_TIMESTAMP .. END_TIMESTAMP), kept 8 days inside
const TS_MIN: i64 = -211_813_488_000_000_000 + 8 * DAY;
const TS_MAX: i64 = 9_223_371_331_200_000_000 - 8 * DAY;
const DAYS_1970_TO_2000: i64 = 10_957;

pub struct ZoneCache {
    zone: pg_sys::Datum,
    scanned: bool,
    lo: i64,
    hi: i64,
    off_lo: i64,
    trans: Vec<(i64, i64)>,
    irregular: bool,
    default_origin: Option<i64>,
    pub pg_calls: u64,
}

impl ZoneCache {
    unsafe fn new(name: &str, mcxt: pg_sys::MemoryContext) -> Self {
        let c = CString::new(name).unwrap_or_else(|_| error!("yunbao: invalid time zone name"));
        let zone = PgMemoryContexts::For(mcxt).switch_to(|_| pg_sys::Datum::from(pg_sys::cstring_to_text(c.as_ptr())));
        ZoneCache { zone, scanned: false, lo: 0, hi: 0, off_lo: 0, trans: Vec::new(), irregular: false, default_origin: None, pg_calls: 0 }
    }
    /// PG: timestamptz AT TIME ZONE zone -> local timestamp
    unsafe fn pg_local(&mut self, t: i64) -> i64 {
        self.pg_calls += 1;
        pgrx::fcinfo::direct_function_call_as_datum(pg_sys::timestamptz_zone, &[Some(self.zone), Some(pg_sys::Datum::from(t))]).unwrap_or_else(|| error!("yunbao: timestamptz_zone returned NULL")).value() as i64
    }
    /// PG: local timestamp AT TIME ZONE zone -> timestamptz (PG decides gaps/overlaps)
    unsafe fn pg_utc(&mut self, l: i64) -> i64 {
        self.pg_calls += 1;
        pgrx::fcinfo::direct_function_call_as_datum(pg_sys::timestamp_zone, &[Some(self.zone), Some(pg_sys::Datum::from(l))]).unwrap_or_else(|| error!("yunbao: timestamp_zone returned NULL")).value() as i64
    }
    unsafe fn off(&mut self, t: i64) -> i64 {
        self.pg_local(t) - t
    }
    /// Offsets once per day over [x, y]; each change is binary-searched to the first microsecond of the new offset.
    unsafe fn scan(&mut self, x: i64, y: i64) -> (i64, Vec<(i64, i64)>) {
        let mut out = Vec::new();
        let mut t = x;
        let mut o = self.off(t);
        let ox = o;
        while t < y {
            let n = (t + DAY).min(y);
            let on = self.off(n);
            if on != o {
                self.find(t, o, n, on, &mut out);
            }
            t = n;
            o = on;
        }
        (ox, out)
    }
    unsafe fn find(&mut self, l: i64, ol: i64, r: i64, or: i64, out: &mut Vec<(i64, i64)>) {
        let (mut a, mut b, mut ob) = (l, r, or);
        while b - a > 1 {
            let m = a + (b - a) / 2;
            let om = self.off(m);
            if om == ol {
                a = m;
            } else {
                b = m;
                ob = om;
            }
        }
        out.push((b, ob));
        if ob != or {
            // a second change inside the same day: the one-day assumption fails -> path 3
            self.irregular = true;
            self.find(b, ob, r, or, out);
        }
    }
    /// Make sure [a - margin, b + margin] is scanned (lazy, grows by at least 400 days).
    unsafe fn ensure(&mut self, a: i64, b: i64) {
        if self.irregular {
            return;
        }
        let a = a.saturating_sub(MARGIN).max(TS_MIN);
        let b = b.saturating_add(MARGIN).min(TS_MAX);
        if !self.scanned {
            let hi = b.max(a.saturating_add(EXTEND)).min(TS_MAX);
            if hi - a > MAX_SPAN {
                self.irregular = true;
                return;
            }
            let (o, tr) = self.scan(a, hi);
            self.lo = a;
            self.hi = hi;
            self.off_lo = o;
            self.trans = tr;
            self.scanned = true;
        } else {
            if a < self.lo {
                let nlo = a.min(self.lo - EXTEND).max(TS_MIN);
                if self.hi - nlo > MAX_SPAN {
                    self.irregular = true;
                    return;
                }
                let old_lo = self.lo;
                let (o, mut tr) = self.scan(nlo, old_lo);
                tr.append(&mut self.trans);
                self.trans = tr;
                self.off_lo = o;
                self.lo = nlo;
            }
            if b > self.hi {
                let nhi = b.max(self.hi.saturating_add(EXTEND)).min(TS_MAX);
                if nhi - self.lo > MAX_SPAN {
                    self.irregular = true;
                    return;
                }
                let old_hi = self.hi;
                let (_, mut tr) = self.scan(old_hi, nhi);
                self.trans.append(&mut tr);
                self.hi = nhi;
            }
        }
        if self.trans.windows(2).any(|w| w[1].0 - w[0].0 < DAY)
            || self.off_lo.abs() >= 2 * DAY
            || self.trans.iter().any(|x| x.1.abs() >= 2 * DAY)
        {
            self.irregular = true;
        }
    }
    fn off_at(&self, t: i64) -> i64 {
        let i = self.trans.partition_point(|&(tt, _)| tt <= t);
        if i == 0 { self.off_lo } else { self.trans[i - 1].1 }
    }
    /// UTC instant -> local wall-clock timestamp.
    pub unsafe fn local(&mut self, t: i64) -> i64 {
        self.ensure(t, t);
        if self.irregular {
            return self.pg_local(t);
        }
        t + self.off_at(t)
    }
    /// Local wall-clock timestamp -> UTC instant, with PG's own rule inside gaps/overlaps.
    pub unsafe fn utc(&mut self, l: i64) -> i64 {
        self.ensure(l, l);
        if self.irregular {
            return self.pg_utc(l);
        }
        let m = self.trans.len();
        if m == 0 {
            return l - self.off_lo; // path 1
        }
        // segment j: j = 0 uses off_lo; j >= 1 starts at trans[j-1].0 with offset trans[j-1].1
        let seg = self.trans.partition_point(|&(tt, o)| tt + o <= l);
        let o = if seg == 0 { self.off_lo } else { self.trans[seg - 1].1 };
        for k in [seg.wrapping_sub(1), seg] {
            if k < m {
                let (tt, oa) = self.trans[k];
                let ob = if k == 0 { self.off_lo } else { self.trans[k - 1].1 };
                if l >= tt + ob.min(oa) && l < tt + ob.max(oa) {
                    return self.pg_utc(l); // inside a skipped or repeated local hour: PG decides
                }
            }
        }
        let u = l - o;
        let seg_start = if seg == 0 { i64::MIN } else { self.trans[seg - 1].0 };
        let seg_end = if seg < m { self.trans[seg].0 } else { i64::MAX };
        if u < seg_start || u >= seg_end {
            return self.pg_utc(l); // defensive: never guess
        }
        u
    }
    unsafe fn default_origin(&mut self) -> i64 {
        if let Some(o) = self.default_origin {
            return o;
        }
        let o = self.pg_utc(2 * DAY); // timestamp '2000-01-03 00:00' AT TIME ZONE z
        self.default_origin = Some(o);
        o
    }
}

#[derive(Default)]
struct FnCache {
    zones: HashMap<String, ZoneCache>,
}

unsafe fn fn_cache<'a>(fcinfo: pg_sys::FunctionCallInfo) -> (&'a mut FnCache, pg_sys::MemoryContext) {
    let flinfo = (*fcinfo).flinfo;
    if flinfo.is_null() {
        error!("yunbao: time_bucket_rs needs a function call context");
    }
    let mcxt = (*flinfo).fn_mcxt;
    if (*flinfo).fn_extra.is_null() {
        let p = PgMemoryContexts::For(mcxt).leak_and_drop_on_delete(FnCache::default());
        (*flinfo).fn_extra = p as *mut std::ffi::c_void;
    }
    (&mut *((*flinfo).fn_extra as *mut FnCache), mcxt)
}

unsafe fn session_tz() -> String {
    let n = CString::new("TimeZone").unwrap();
    let p = pg_sys::GetConfigOption(n.as_ptr(), false, false);
    if p.is_null() {
        error!("yunbao: TimeZone is not set");
    }
    CStr::from_ptr(p).to_string_lossy().into_owned()
}

unsafe fn interval_text(iv: &Interval) -> String {
    let d = iv.clone().into_datum().unwrap();
    let p = pgrx::fcinfo::direct_function_call_as_datum(pg_sys::interval_out, &[Some(d)]).unwrap().cast_mut_ptr::<std::ffi::c_char>();
    CStr::from_ptr(p).to_string_lossy().into_owned()
}

// ---- calendar (proleptic Gregorian, astronomical years; same as PG) ------------------------------
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}
fn civil_from_days(z: i64) -> (i64, i64, i64) {
    let z = z + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (if m <= 2 { y + 1 } else { y }, m, d)
}
fn leap(y: i64) -> bool {
    y.rem_euclid(4) == 0 && (y.rem_euclid(100) != 0 || y.rem_euclid(400) == 0)
}
fn dim(y: i64, m: i64) -> i64 {
    match m {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        _ => if leap(y) { 29 } else { 28 },
    }
}
/// (year, month, day, time-of-day us) of a timestamp (us since 2000-01-01 00:00).
pub fn split(ts: i64) -> (i64, i64, i64, i64) {
    let days = ts.div_euclid(DAY);
    let (y, m, d) = civil_from_days(days + DAYS_1970_TO_2000);
    (y, m, d, ts.rem_euclid(DAY))
}
fn join(y: i64, m: i64, d: i64, tm: i64) -> i64 {
    (days_from_civil(y, m, d) - DAYS_1970_TO_2000)
        .checked_mul(DAY)
        .and_then(|x| x.checked_add(tm))
        .unwrap_or_else(|| error!("timestamp out of range"))
}
/// timestamp + n months, PG rule: day clamped to the end of a shorter month, time kept.
pub fn add_months(ts: i64, n: i64) -> i64 {
    let (y, m, d, tm) = split(ts);
    let t = y * 12 + (m - 1) + n;
    let (ny, nm) = (t.div_euclid(12), t.rem_euclid(12) + 1);
    join(ny, nm, d.min(dim(ny, nm)), tm)
}
/// PG date_bin: origin + floor((src - origin) / stride) * stride, rounding toward -infinity.
pub fn date_bin(stride: i64, src: i64, origin: i64) -> i64 {
    let diff = src.checked_sub(origin).unwrap_or_else(|| error!("interval out of range"));
    let m = diff % stride;
    let mut r = origin + (diff - m);
    if m < 0 {
        r = r.checked_sub(stride).unwrap_or_else(|| error!("timestamp out of range"));
    }
    r
}

/// Infinite origin: make the same PG call the plpgsql version makes, so PG raises its own error
/// (same SQLSTATE and the same translated message under any lc_messages).
unsafe fn pg_raise_origin_bin(width: &Interval, t: i64, o: TimestampWithTimeZone) -> ! {
    let _ = pgrx::fcinfo::direct_function_call_as_datum(pg_sys::timestamptz_bin, &[width.clone().into_datum(), Some(pg_sys::Datum::from(t)), o.into_datum()]);
    error!("origin out of range")
}
unsafe fn pg_raise_infinity_to_int() -> ! {
    let cs = CString::new("Infinity").unwrap();
    let n = pgrx::fcinfo::direct_function_call_as_datum(pg_sys::numeric_in, &[Some(pg_sys::Datum::from(cs.as_ptr() as usize)), Some(pg_sys::Datum::from(0usize)), Some(pg_sys::Datum::from(-1i32))]);
    let _ = pgrx::fcinfo::direct_function_call_as_datum(pg_sys::numeric_int4, &[n]);
    error!("cannot convert infinity to integer")
}

/// Bucket [start, end) in UTC microseconds; same rules as the plpgsql time_bucket_range (DESIGN 14.1).
unsafe fn bucket(width: &Interval, ts: TimestampWithTimeZone, origin: Option<TimestampWithTimeZone>, tz: Option<&str>, fcinfo: pg_sys::FunctionCallInfo) -> (i64, i64) {
    if !ts.is_finite() {
        error!("yunbao: time_bucket does not accept infinite timestamps");
    }
    let t: i64 = ts.into_inner();
    let (m, d, tp) = (width.months() as i64, width.days() as i64, width.micros());
    if m == 0 && d == 0 {
        if tp <= 0 {
            error!("yunbao: time_bucket width must be positive (got {})", interval_text(width));
        }
        let oa = match origin {
            Some(o) => {
                if !o.is_finite() {
                    pg_raise_origin_bin(width, t, o);
                }
                o.into_inner()
            }
            None => zone(tz, fcinfo).default_origin(),
        };
        let s = date_bin(tp, t, oa);
        return (s, s.checked_add(tp).unwrap_or_else(|| error!("timestamp out of range")));
    }
    if m != 0 && (d != 0 || tp != 0) {
        error!("yunbao: time_bucket width cannot mix months/years with days or time (got {})", interval_text(width));
    }
    if m < 0 || d < 0 || tp < 0 {
        error!("yunbao: time_bucket width must be positive (got {})", interval_text(width));
    }
    let z = zone(tz, fcinfo);
    let lo = z.local(t);
    if m != 0 {
        let o = match origin {
            Some(o) if !o.is_finite() => pg_raise_infinity_to_int(),
            Some(o) => z.local(o.into_inner()),
            None => 0, // local 2000-01-01 00:00
        };
        let (yl, ml, _, _) = split(lo);
        let (yo, mo, _, _) = split(o);
        let mut md = (yl - yo) * 12 + (ml - mo);
        if add_months(o, md) > lo {
            md -= 1;
        }
        let k = md.div_euclid(m) * m;
        let s = add_months(o, k);
        let e = add_months(s, m);
        (z.utc(s), z.utc(e))
    } else {
        let o = match origin {
            Some(o) if !o.is_finite() => pg_raise_origin_bin(width, t, o),
            Some(o) => z.local(o.into_inner()),
            None => 2 * DAY, // local Monday 2000-01-03 00:00
        };
        let stride = d.checked_mul(DAY).and_then(|x| x.checked_add(tp)).unwrap_or_else(|| error!("interval out of range"));
        let s = date_bin(stride, lo, o);
        let e = s.checked_add(stride).unwrap_or_else(|| error!("timestamp out of range"));
        (z.utc(s), z.utc(e))
    }
}

unsafe fn zone<'a>(tz: Option<&str>, fcinfo: pg_sys::FunctionCallInfo) -> &'a mut ZoneCache {
    let name = match tz {
        Some(s) => s.to_string(),
        None => session_tz(),
    };
    let (c, mcxt) = fn_cache(fcinfo);
    if !c.zones.contains_key(&name) {
        let zc = ZoneCache::new(&name, mcxt);
        c.zones.insert(name.clone(), zc);
    }
    c.zones.get_mut(&name).unwrap()
}

fn to_ts(us: i64) -> TimestampWithTimeZone {
    TimestampWithTimeZone::try_from(us).unwrap_or_else(|_| error!("timestamp out of range"))
}

/// Rust time_bucket: same parameters and results as yunbao.time_bucket (DESIGN 15.8).
#[pg_extern(stable, parallel_safe)]
fn time_bucket_rs(
    width: Option<Interval>,
    ts: Option<TimestampWithTimeZone>,
    origin: default!(Option<TimestampWithTimeZone>, "NULL"),
    tz: default!(Option<&str>, "NULL"),
    fcinfo: pg_sys::FunctionCallInfo,
) -> Option<TimestampWithTimeZone> {
    let (w, t) = (width?, ts?);
    let (s, e) = unsafe { bucket(&w, t, origin, tz, fcinfo) };
    if s == e {
        // same as the plpgsql time_bucket = lower(time_bucket_range): an empty range has no lower bound
        // (happens only for a local day that does not exist, e.g. Pacific/Apia 2011-12-30, with a non-midnight origin)
        return None;
    }
    Some(to_ts(s))
}

/// Rust time_bucket_range: same parameters and results as yunbao.time_bucket_range (DESIGN 15.8).
#[pg_extern(stable, parallel_safe)]
fn time_bucket_range_rs(
    width: Option<Interval>,
    ts: Option<TimestampWithTimeZone>,
    origin: default!(Option<TimestampWithTimeZone>, "NULL"),
    tz: default!(Option<&str>, "NULL"),
    fcinfo: pg_sys::FunctionCallInfo,
) -> Option<Range<TimestampWithTimeZone>> {
    let (w, t) = (width?, ts?);
    let (s, e) = unsafe { bucket(&w, t, origin, tz, fcinfo) };
    Some(Range::new(RangeBound::Inclusive(to_ts(s)), RangeBound::Exclusive(to_ts(e))))
}

/// Internal / test helper: the transition table the scan builds for [from, to] (offsets in seconds).
/// Shows that equal end-point offsets do not mean "no change", and how many PG offset calls were needed.
#[pg_extern(stable, parallel_safe)]
fn yb_tz_transitions(tz: &str, from: TimestampWithTimeZone, to: TimestampWithTimeZone, fcinfo: pg_sys::FunctionCallInfo) -> JsonB {
    let _ = fcinfo;
    let (a, b) = (from.into_inner(), to.into_inner());
    if b < a {
        error!("yunbao: to must be >= from");
    }
    unsafe {
        let mut z = ZoneCache::new(tz, pg_sys::CurrentMemoryContext);
        z.ensure(a, b);
        let mut ob = z.off_lo;
        let mut list = Vec::new();
        for &(tt, oa) in z.trans.iter() {
            if tt >= a && tt <= b {
                list.push(json!({"at": to_ts(tt), "offset_before_s": ob as f64 / 1e6, "offset_after_s": oa as f64 / 1e6}));
            }
            ob = oa;
        }
        let path = if z.irregular { 3 } else if list.is_empty() { 1 } else { 2 };
        JsonB(json!({
            "zone": tz,
            "offset_at_from_s": if z.irregular { serde_json::Value::Null } else { json!(z.off_at(a) as f64 / 1e6) },
            "offset_at_to_s": if z.irregular { serde_json::Value::Null } else { json!(z.off_at(b) as f64 / 1e6) },
            "transitions": list,
            "irregular": z.irregular,
            "path": path,
            "scanned_days": (z.hi - z.lo) / DAY,
            "pg_offset_calls": z.pg_calls,
        }))
    }
}
