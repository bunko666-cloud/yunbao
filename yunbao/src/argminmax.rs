//! arg_max / arg_min for any argument and value types that have a default btree ordering.
//! Tie rule: equal values -> the smaller arg wins (deterministic, order independent).
//! Raw V1 C functions because the SQL signature uses anyelement + anycompatible.
use crate::points::agg_context;
use pgrx::fcinfo::{pg_arg_is_null, pg_get_collation, pg_getarg_datum_raw, pg_getarg_type, pg_return_null};
use pgrx::prelude::*;
use pgrx::{pg_sys, PgMemoryContexts};

struct ArgState {
    arg: pg_sys::Datum,
    val: pg_sys::Datum,
    arg_byval: bool,
    arg_len: i16,
    val_byval: bool,
    val_len: i16,
    arg_cmp: *mut pg_sys::FmgrInfo,
    val_cmp: *mut pg_sys::FmgrInfo,
    coll: pg_sys::Oid,
}

unsafe fn cmp_info(oid: pg_sys::Oid, what: &str) -> *mut pg_sys::FmgrInfo {
    let tc = pg_sys::lookup_type_cache(oid, pg_sys::TYPECACHE_CMP_PROC_FINFO as i32);
    if tc.is_null() || (*tc).cmp_proc_finfo.fn_oid == pg_sys::InvalidOid {
        error!("yunbao: the {what} type (oid {:?}) has no default btree ordering", oid);
    }
    &mut (*tc).cmp_proc_finfo
}

unsafe fn cmp(f: *mut pg_sys::FmgrInfo, coll: pg_sys::Oid, a: pg_sys::Datum, b: pg_sys::Datum) -> i32 {
    pg_sys::FunctionCall2Coll(f, coll, a, b).value() as i32
}

unsafe fn lenbyval(oid: pg_sys::Oid) -> (i16, bool) {
    let mut len: i16 = 0;
    let mut byval = false;
    pg_sys::get_typlenbyval(oid, &mut len, &mut byval);
    (len, byval)
}

unsafe fn arg_trans(fcinfo: pg_sys::FunctionCallInfo, want_max: bool) -> pg_sys::Datum {
    let ctx = agg_context(fcinfo, if want_max { "arg_max" } else { "arg_min" });
    let mut st: *mut ArgState = if pg_arg_is_null(fcinfo, 0) {
        std::ptr::null_mut()
    } else {
        pg_getarg_datum_raw(fcinfo, 0).cast_mut_ptr::<ArgState>()
    };
    if pg_arg_is_null(fcinfo, 1) || pg_arg_is_null(fcinfo, 2) {
        return if st.is_null() { pg_return_null(fcinfo) } else { pg_sys::Datum::from(st) };
    }
    let a = pg_getarg_datum_raw(fcinfo, 1);
    let v = pg_getarg_datum_raw(fcinfo, 2);
    let mut mc = PgMemoryContexts::For(ctx);
    if st.is_null() {
        let at = pg_getarg_type(fcinfo, 1);
        let vt = pg_getarg_type(fcinfo, 2);
        let (al, ab) = lenbyval(at);
        let (vl, vb) = lenbyval(vt);
        let mut coll = pg_get_collation(fcinfo);
        if coll == pg_sys::InvalidOid {
            coll = pg_sys::DEFAULT_COLLATION_OID;
        }
        let arg_cmp = cmp_info(at, "arg");
        let val_cmp = cmp_info(vt, "value");
        st = mc.switch_to(|c| {
            c.leak_and_drop_on_delete(ArgState {
                arg: pg_sys::datumCopy(a, ab, al as i32),
                val: pg_sys::datumCopy(v, vb, vl as i32),
                arg_byval: ab,
                arg_len: al,
                val_byval: vb,
                val_len: vl,
                arg_cmp,
                val_cmp,
                coll,
            })
        });
        return pg_sys::Datum::from(st);
    }
    let s = &mut *st;
    let c = cmp(s.val_cmp, s.coll, v, s.val);
    let better = if c == 0 {
        cmp(s.arg_cmp, s.coll, a, s.arg) < 0
    } else if want_max {
        c > 0
    } else {
        c < 0
    };
    if better {
        mc.switch_to(|_| {
            if !s.arg_byval {
                pg_sys::pfree(s.arg.cast_mut_ptr());
            }
            if !s.val_byval {
                pg_sys::pfree(s.val.cast_mut_ptr());
            }
            s.arg = pg_sys::datumCopy(a, s.arg_byval, s.arg_len as i32);
            s.val = pg_sys::datumCopy(v, s.val_byval, s.val_len as i32);
        });
    }
    pg_sys::Datum::from(st)
}

static V1: pg_sys::Pg_finfo_record = pg_sys::Pg_finfo_record { api_version: 1 };

#[no_mangle]
pub extern "C" fn pg_finfo_yb_arg_max_trans() -> &'static pg_sys::Pg_finfo_record { &V1 }
#[no_mangle]
pub extern "C" fn pg_finfo_yb_arg_min_trans() -> &'static pg_sys::Pg_finfo_record { &V1 }
#[no_mangle]
pub extern "C" fn pg_finfo_yb_arg_final() -> &'static pg_sys::Pg_finfo_record { &V1 }

#[no_mangle]
#[pg_guard]
pub unsafe extern "C-unwind" fn yb_arg_max_trans(fcinfo: pg_sys::FunctionCallInfo) -> pg_sys::Datum {
    arg_trans(fcinfo, true)
}

#[no_mangle]
#[pg_guard]
pub unsafe extern "C-unwind" fn yb_arg_min_trans(fcinfo: pg_sys::FunctionCallInfo) -> pg_sys::Datum {
    arg_trans(fcinfo, false)
}

#[no_mangle]
#[pg_guard]
pub unsafe extern "C-unwind" fn yb_arg_final(fcinfo: pg_sys::FunctionCallInfo) -> pg_sys::Datum {
    if pg_arg_is_null(fcinfo, 0) {
        return pg_return_null(fcinfo);
    }
    let st = pg_getarg_datum_raw(fcinfo, 0).cast_mut_ptr::<ArgState>();
    if st.is_null() {
        return pg_return_null(fcinfo);
    }
    let s = &*st;
    pg_sys::datumCopy(s.arg, s.arg_byval, s.arg_len as i32)
}
