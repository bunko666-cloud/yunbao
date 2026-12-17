//! yunbao (雲豹): time-series aggregates for PostgreSQL. v0.3 prototype (not released).
//! Clean-room: designed from documented behaviour only (see docs/DESIGN.md).
use pgrx::prelude::*;

::pgrx::pg_module_magic!(name, version);

pub mod argminmax;
pub mod counter;
pub mod explain;
pub mod icounter;
pub mod points;
pub mod quality;
pub mod series;
pub mod state;
pub mod tbucket;
pub mod usage;

/// Library version string.
#[pg_extern(immutable, parallel_safe)]
fn yunbao_version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

extension_sql!(
    r#"
-- counter_agg ---------------------------------------------------------------
CREATE AGGREGATE counter_agg(ts timestamptz, value double precision) (
    SFUNC = yb_points_trans, STYPE = internal, FINALFUNC = yb_counter_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_agg(ts timestamptz, value double precision, policy text) (
    SFUNC = yb_counter_trans_p, STYPE = internal, FINALFUNC = yb_counter_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_agg(ts timestamptz, value double precision, policy text, epoch bigint) (
    SFUNC = yb_counter_trans_pe, STYPE = internal, FINALFUNC = yb_counter_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_agg(ts timestamptz, value double precision, policy text, epoch bigint, bucket tstzrange) (
    SFUNC = yb_counter_trans_peb, STYPE = internal, FINALFUNC = yb_counter_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);

CREATE AGGREGATE counter_agg(ts timestamptz, value double precision, policy text, epoch bigint, bucket tstzrange, rollover_max double precision, rollover_step double precision, rollover_near_max double precision, rollover_near_zero double precision) (
    SFUNC = yb_counter_trans_roll, STYPE = internal, FINALFUNC = yb_counter_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
CREATE AGGREGATE rollup(counter_state, on_overlap text, gap text) (
    SFUNC = yb_counter_rollup_trans2, STYPE = internal, FINALFUNC = yb_counter_rollup_final,
    COMBINEFUNC = yb_counter_rollup_combine, SERIALFUNC = yb_counter_rollup_serial,
    DESERIALFUNC = yb_counter_rollup_deserial, PARALLEL = SAFE);
CREATE AGGREGATE rollup(counter_state) (
    SFUNC = yb_counter_rollup_trans, STYPE = internal, FINALFUNC = yb_counter_rollup_final,
    COMBINEFUNC = yb_counter_rollup_combine, SERIALFUNC = yb_counter_rollup_serial,
    DESERIALFUNC = yb_counter_rollup_deserial, PARALLEL = SAFE);
-- counter_agg (bigint & integer exact overloads) ----------------------------
CREATE AGGREGATE counter_agg(ts timestamptz, value bigint) (
    SFUNC = yb_icounter_trans, STYPE = internal, FINALFUNC = yb_icounter_final,
    COMBINEFUNC = yb_icounter_combine, SERIALFUNC = yb_icounter_serial,
    DESERIALFUNC = yb_icounter_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_agg(ts timestamptz, value bigint, policy text) (
    SFUNC = yb_icounter_trans_p, STYPE = internal, FINALFUNC = yb_icounter_final,
    COMBINEFUNC = yb_icounter_combine, SERIALFUNC = yb_icounter_serial,
    DESERIALFUNC = yb_icounter_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_agg(ts timestamptz, value bigint, policy text, epoch bigint) (
    SFUNC = yb_icounter_trans_pe, STYPE = internal, FINALFUNC = yb_icounter_final,
    COMBINEFUNC = yb_icounter_combine, SERIALFUNC = yb_icounter_serial,
    DESERIALFUNC = yb_icounter_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_agg(ts timestamptz, value bigint, policy text, epoch bigint, bucket tstzrange) (
    SFUNC = yb_icounter_trans_peb, STYPE = internal, FINALFUNC = yb_icounter_final,
    COMBINEFUNC = yb_icounter_combine, SERIALFUNC = yb_icounter_serial,
    DESERIALFUNC = yb_icounter_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_agg(ts timestamptz, value bigint, policy text, epoch bigint, bucket tstzrange, rollover_max bigint, rollover_step bigint, rollover_near_max bigint, rollover_near_zero bigint) (
    SFUNC = yb_icounter_trans_roll, STYPE = internal, FINALFUNC = yb_icounter_final,
    COMBINEFUNC = yb_icounter_combine, SERIALFUNC = yb_icounter_serial,
    DESERIALFUNC = yb_icounter_deserial, PARALLEL = SAFE);

CREATE AGGREGATE counter_agg(ts timestamptz, value integer) (
    SFUNC = yb_i4counter_trans, STYPE = internal, FINALFUNC = yb_icounter_final,
    COMBINEFUNC = yb_icounter_combine, SERIALFUNC = yb_icounter_serial,
    DESERIALFUNC = yb_icounter_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_agg(ts timestamptz, value integer, policy text) (
    SFUNC = yb_i4counter_trans_p, STYPE = internal, FINALFUNC = yb_icounter_final,
    COMBINEFUNC = yb_icounter_combine, SERIALFUNC = yb_icounter_serial,
    DESERIALFUNC = yb_icounter_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_agg(ts timestamptz, value integer, policy text, epoch bigint) (
    SFUNC = yb_i4counter_trans_pe, STYPE = internal, FINALFUNC = yb_icounter_final,
    COMBINEFUNC = yb_icounter_combine, SERIALFUNC = yb_icounter_serial,
    DESERIALFUNC = yb_icounter_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_agg(ts timestamptz, value integer, policy text, epoch bigint, bucket tstzrange) (
    SFUNC = yb_i4counter_trans_peb, STYPE = internal, FINALFUNC = yb_icounter_final,
    COMBINEFUNC = yb_icounter_combine, SERIALFUNC = yb_icounter_serial,
    DESERIALFUNC = yb_icounter_deserial, PARALLEL = SAFE);

CREATE AGGREGATE rollup(icounter_state) (
    SFUNC = yb_icounter_rollup_trans, STYPE = internal, FINALFUNC = yb_icounter_rollup_final,
    COMBINEFUNC = yb_icounter_rollup_combine, SERIALFUNC = yb_icounter_rollup_serial,
    DESERIALFUNC = yb_icounter_rollup_deserial, PARALLEL = SAFE);
CREATE AGGREGATE rollup(icounter_state, on_overlap text, gap text) (
    SFUNC = yb_icounter_rollup_trans2, STYPE = internal, FINALFUNC = yb_icounter_rollup_final,
    COMBINEFUNC = yb_icounter_rollup_combine, SERIALFUNC = yb_icounter_rollup_serial,
    DESERIALFUNC = yb_icounter_rollup_deserial, PARALLEL = SAFE);
-- series / resample ---------------------------------------------------------
CREATE AGGREGATE series_agg(ts timestamptz, value double precision) (
    SFUNC = yb_points_trans, STYPE = internal, FINALFUNC = yb_series_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
-- state_agg -----------------------------------------------------------------
CREATE AGGREGATE state_agg(ts timestamptz, state text) (
    SFUNC = yb_state_trans, STYPE = internal, FINALFUNC = yb_state_final,
    COMBINEFUNC = yb_state_combine, SERIALFUNC = yb_state_serial,
    DESERIALFUNC = yb_state_deserial, PARALLEL = SAFE);
-- quality -------------------------------------------------------------------
CREATE AGGREGATE quality_agg(ts timestamptz, value double precision, max_gap interval, spike_threshold double precision) (
    SFUNC = yb_quality_trans, STYPE = internal, FINALFUNC = yb_quality_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
CREATE AGGREGATE quality_agg(ts timestamptz, value double precision, max_gap interval, spike_threshold double precision, spike_mode text) (
    SFUNC = yb_quality_trans_m, STYPE = internal, FINALFUNC = yb_quality_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
-- arg_max / arg_min (raw C functions, polymorphic) ---------------------------
CREATE FUNCTION yb_arg_max_trans(internal, anyelement, anycompatible) RETURNS internal
    AS 'MODULE_PATHNAME', 'yb_arg_max_trans' LANGUAGE C IMMUTABLE PARALLEL SAFE;
CREATE FUNCTION yb_arg_min_trans(internal, anyelement, anycompatible) RETURNS internal
    AS 'MODULE_PATHNAME', 'yb_arg_min_trans' LANGUAGE C IMMUTABLE PARALLEL SAFE;
CREATE FUNCTION yb_arg_final(internal, anyelement, anycompatible) RETURNS anyelement
    AS 'MODULE_PATHNAME', 'yb_arg_final' LANGUAGE C IMMUTABLE PARALLEL SAFE;
CREATE AGGREGATE arg_max(arg anyelement, val anycompatible) (
    SFUNC = yb_arg_max_trans, STYPE = internal, FINALFUNC = yb_arg_final,
    FINALFUNC_EXTRA, PARALLEL = SAFE);
CREATE AGGREGATE arg_min(arg anyelement, val anycompatible) (
    SFUNC = yb_arg_min_trans, STYPE = internal, FINALFUNC = yb_arg_final,
    FINALFUNC_EXTRA, PARALLEL = SAFE);

-- counter_series_agg (batch 2) -----------------------------------------------
CREATE AGGREGATE counter_series_agg(ts timestamptz, value double precision) (
    SFUNC = yb_points_trans, STYPE = internal, FINALFUNC = yb_counter_series_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_series_agg(ts timestamptz, value double precision, policy text) (
    SFUNC = yb_counter_trans_p, STYPE = internal, FINALFUNC = yb_counter_series_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_series_agg(ts timestamptz, value double precision, policy text, epoch bigint) (
    SFUNC = yb_counter_trans_pe, STYPE = internal, FINALFUNC = yb_counter_series_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
CREATE AGGREGATE counter_series_agg(ts timestamptz, value double precision, policy text, epoch bigint, snap interval, snap_tolerance interval) (
    SFUNC = yb_counter_series_trans_snap, STYPE = internal, FINALFUNC = yb_counter_series_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);

CREATE AGGREGATE counter_series_agg(ts timestamptz, value double precision, policy text, epoch bigint, snap interval, snap_tolerance interval, rollover_max double precision, rollover_step double precision, rollover_near_max double precision, rollover_near_zero double precision) (
    SFUNC = yb_counter_series_trans_roll, STYPE = internal, FINALFUNC = yb_counter_series_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
-- bucket_usage(s, tstzrange[], max_gap) keeps the v0.2 arity: a 4-argument tstzrange[] overload would make the common
-- grid call bucket_usage(s, '...', '...', '15 minutes') with untyped literals ambiguous. on_gap for a range list: bucket_usage_ranges.
CREATE FUNCTION bucket_usage_ranges(s counter_series_state, buckets tstzrange[], max_gap interval DEFAULT NULL, on_gap text DEFAULT 'interpolate')
RETURNS TABLE (idx int, bucket_start timestamptz, bucket_end timestamptz, usage double precision,
               readings bigint, max_span_seconds double precision, unknown_seconds double precision, rollover_count bigint, status text)
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT * FROM yunbao.yb_bucket_usage_arrays(s,
    ARRAY(SELECT CASE WHEN isempty(b) OR lower_inf(b) THEN NULL ELSE lower(b) END FROM unnest(buckets) WITH ORDINALITY u(b, o) ORDER BY o),
    ARRAY(SELECT CASE WHEN isempty(b) OR upper_inf(b) THEN NULL ELSE upper(b) END FROM unnest(buckets) WITH ORDINALITY u(b, o) ORDER BY o),
    max_gap, on_gap)
$$;
CREATE FUNCTION bucket_usage(s counter_series_state, buckets tstzrange[], max_gap interval DEFAULT NULL)
RETURNS TABLE (idx int, bucket_start timestamptz, bucket_end timestamptz, usage double precision,
               readings bigint, max_span_seconds double precision, unknown_seconds double precision, rollover_count bigint, status text)
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT * FROM yunbao.bucket_usage_ranges(s, buckets, max_gap, 'interpolate')
$$;
-- time_bucket (batch 2) -------------------------------------------------------
-- months/years -> calendar months in tz (default origin 2000-01-01 00:00 local);
-- days/weeks (with optional time part) -> local wall-clock via date_bin (default origin Monday 2000-01-03 00:00 local);
-- pure time widths (hours, minutes, '24 hours') -> absolute time via date_bin (default origin Monday 2000-01-03 00:00 local, as an instant).
CREATE FUNCTION time_bucket_range(width interval, ts timestamptz, origin timestamptz DEFAULT NULL, tz text DEFAULT NULL)
RETURNS tstzrange LANGUAGE plpgsql STABLE PARALLEL SAFE AS $$
DECLARE
  z text := coalesce(tz, current_setting('TimeZone'));
  m int; d int; tp interval; lo timestamp; o timestamp; md int; k int; s timestamp; oa timestamptz; sa timestamptz;
BEGIN
  IF width IS NULL OR ts IS NULL THEN RETURN NULL; END IF;
  IF NOT isfinite(ts) THEN RAISE EXCEPTION 'yunbao: time_bucket does not accept infinite timestamps'; END IF;
  m := (extract(year FROM width) * 12 + extract(month FROM width))::int;
  d := extract(day FROM width)::int;
  tp := width - make_interval(months => m, days => d);
  IF m <> 0 THEN
    IF d <> 0 OR tp <> interval '0' THEN
      RAISE EXCEPTION 'yunbao: time_bucket width cannot mix months/years with days or time (got %)', width;
    END IF;
    IF m < 0 THEN RAISE EXCEPTION 'yunbao: time_bucket width must be positive (got %)', width; END IF;
    lo := ts AT TIME ZONE z;
    o := coalesce(origin AT TIME ZONE z, timestamp '2000-01-01 00:00');
    md := (extract(year FROM lo)::int - extract(year FROM o)::int) * 12 + (extract(month FROM lo)::int - extract(month FROM o)::int);
    IF o + make_interval(months => md) > lo THEN md := md - 1; END IF;
    k := floor(md::numeric / m)::int * m;
    s := o + make_interval(months => k);
    RETURN tstzrange(s AT TIME ZONE z, (s + make_interval(months => m)) AT TIME ZONE z, '[)');
  ELSIF d <> 0 THEN
    IF d < 0 OR tp < interval '0' THEN RAISE EXCEPTION 'yunbao: time_bucket width must be positive (got %)', width; END IF;
    lo := ts AT TIME ZONE z;
    o := coalesce(origin AT TIME ZONE z, timestamp '2000-01-03 00:00');
    s := date_bin(width, lo, o);
    RETURN tstzrange(s AT TIME ZONE z, (s + width) AT TIME ZONE z, '[)');
  ELSE
    IF tp <= interval '0' THEN RAISE EXCEPTION 'yunbao: time_bucket width must be positive (got %)', width; END IF;
    oa := coalesce(origin, timestamp '2000-01-03 00:00' AT TIME ZONE z);
    sa := date_bin(width, ts, oa);
    RETURN tstzrange(sa, sa + width, '[)');
  END IF;
END $$;
CREATE FUNCTION time_bucket(width interval, ts timestamptz, origin timestamptz DEFAULT NULL, tz text DEFAULT NULL)
RETURNS timestamptz LANGUAGE sql STABLE PARALLEL SAFE AS $$ SELECT lower(yunbao.time_bucket_range(width, ts, origin, tz)) $$;
"#,
    name = "yunbao_aggregates",
    finalize
);

#[cfg(any(test, feature = "pg_test"))]
#[pg_schema]
mod tests {
    use pgrx::prelude::*;

    fn one_i64(q: &str) -> i64 {
        Spi::get_one::<i64>(q).unwrap().unwrap()
    }
    fn one_text(q: &str) -> String {
        Spi::get_one::<String>(q).unwrap().unwrap()
    }
    fn one_bool(q: &str) -> bool {
        Spi::get_one::<bool>(q).unwrap().unwrap()
    }
    fn mk_err() {
        Spi::run(
            "CREATE OR REPLACE FUNCTION pg_temp.err(q text) RETURNS text LANGUAGE plpgsql AS $f$
             BEGIN EXECUTE q; RETURN 'no error'; EXCEPTION WHEN OTHERS THEN RETURN 'ERROR: ' || SQLERRM; END $f$",
        )
        .unwrap();
    }
    fn err(q: &str) -> String {
        mk_err();
        one_text(&format!("SELECT pg_temp.err({})", pgrx::spi::quote_literal(q)))
    }

    #[pg_test]
    fn t_counter_reset_hand() {
        let v = Spi::get_one::<f64>(
            "SELECT yunbao.delta(yunbao.counter_agg(t, v)) FROM (VALUES
              ('2026-01-01 00:00+08'::timestamptz, 10.0::float8),
              ('2026-01-01 00:15+08', 12.0), ('2026-01-01 00:30+08', 1.0),
              ('2026-01-01 00:45+08', 3.0)) x(t, v)",
        )
        .unwrap()
        .unwrap();
        assert_eq!(v, 5.0); // 2 + 1(reset) + 2
    }

    #[pg_test]
    fn t_arg_max_tie() {
        let v = Spi::get_one::<String>(
            "SELECT yunbao.arg_max(a, b) FROM (VALUES ('z', 5), ('b', 5), ('c', 1)) x(a, b)",
        )
        .unwrap()
        .unwrap();
        assert_eq!(v, "b");
    }

    /// points buffer serialization v2 round trip (parallel workers), all optional fields set
    #[pg_test]
    fn t_points_serial_v2_roundtrip() {
        use crate::points::*;
        let s = PointsState {
            pts: vec![Pt { ts: 1, v: 2.5, epoch: None }, Pt { ts: -7, v: -0.0, epoch: Some(9) }],
            policy: Some(POLICY_IGNORE),
            gap_us: Some(900_000_000),
            thr: Some(1.5),
            mode: Some(2),
            snap: Some((900_000_000, 120_000_000)),
            bucket: Some((-5, 5)),
        };
        let d = decode(&encode(&s));
        assert_eq!(d.pts, s.pts);
        assert_eq!((d.policy, d.gap_us, d.thr, d.mode, d.snap, d.bucket), (s.policy, s.gap_us, s.thr, s.mode, s.snap, s.bucket));
        let e = decode(&encode(&PointsState::default()));
        assert_eq!((e.pts.len(), e.policy, e.mode, e.snap, e.bucket), (0, None, None, None, None));
    }

    /// counter_state v2 text round trip and on-disk (binary) round trip; counter_series_state with snap too
    #[pg_test]
    fn t_state_roundtrips() {
        Spi::run("CREATE TEMP TABLE st AS SELECT yunbao.counter_agg(t, v, 'reset', NULL, tstzrange('2026-01-01 00:00+08','2026-01-01 01:00+08')) cs,
                  yunbao.counter_series_agg(t, v, 'reset', NULL, '15 minutes', '2 minutes') ss
                  FROM (VALUES ('2026-01-01 00:00:30+08'::timestamptz, 1::float8), ('2026-01-01 00:14:10+08', 3), ('2026-01-01 00:40+08', 4)) x(t, v)").unwrap();
        assert!(one_bool("SELECT cs::text = (cs::text)::yunbao.counter_state::text AND ss::text = (ss::text)::yunbao.counter_series_state::text FROM st"));
        assert!(one_bool("SELECT cs::text LIKE '{\"v\":2,%' AND cs::text LIKE '%\"bucket_start\":%' FROM st"));
        assert_eq!(one_i64("SELECT yunbao.snap_outliers(ss) FROM st"), 1); // 00:40 is 5 min from the grid
        assert_eq!(one_text("SELECT (yunbao.explain(ss)->'snap'->>'snapped') FROM st"), "2");
    }

    /// a v1 state (from v0.1/v0.2 text) is still readable; v1 + v2 without/with buckets bridge like v0.2
    #[pg_test]
    fn t_v1_v2_mixing() {
        let v1 = r#"{"v":1,"policy":"reset","n":2,"first_ts":0,"first_val":1.0,"first_epoch":null,"last_ts":900000000,"last_val":3.0,"last_epoch":null,"delta":2.0,"drops":0,"epoch_changes":0}"#;
        assert_eq!(Spi::get_one::<f64>(&format!("SELECT yunbao.delta('{v1}'::yunbao.counter_state)")).unwrap().unwrap(), 2.0);
        assert!(one_bool(&format!("SELECT yunbao.bucket_range('{v1}'::yunbao.counter_state) IS NULL")));
        assert_eq!(one_text(&format!("SELECT yunbao.explain('{v1}'::yunbao.counter_state)->>'v'")), "1");
        // v2 state 2 hours later with a bucket; rollup with a v1 state bridges (old behaviour), result v2, no bucket
        let q = format!(
            "SELECT yunbao.rollup(s)::text FROM (SELECT '{v1}'::yunbao.counter_state s UNION ALL
               SELECT yunbao.counter_agg(t, v, 'reset', NULL, tstzrange('2000-01-01 03:00+00','2000-01-01 04:00+00'))
               FROM (VALUES ('2000-01-01 03:00+00'::timestamptz, 10::float8), ('2000-01-01 03:15+00', 11)) x(t, v)) z"
        );
        let r = one_text(&q);
        assert!(r.starts_with("{\"v\":2,"), "{r}");
        assert!(r.contains("\"delta\":10.0") && r.contains("\"bucket_start\":null"), "{r}"); // 2 + (10-3) + 1
        // unknown version still errors
        assert!(err("SELECT yunbao.delta('{\"v\":3,\"policy\":\"reset\",\"n\":1,\"first_ts\":0,\"first_val\":1.0,\"first_epoch\":null,\"last_ts\":0,\"last_val\":1.0,\"last_epoch\":null,\"delta\":0.0,\"drops\":0,\"epoch_changes\":0}'::yunbao.counter_state)").contains("unsupported counter_state version 3"));
    }

    /// D5 / D6 error messages name both ranges; skip_identical; gap modes
    #[pg_test]
    fn t_rollup_messages() {
        Spi::run("SET TimeZone = 'UTC'").unwrap();
        Spi::run("CREATE TEMP TABLE r AS
            SELECT d, yunbao.counter_agg(t, v, 'reset', NULL, tstzrange(d, d + interval '1 hour')) cs
            FROM (VALUES ('2026-01-01 00:00+00'::timestamptz, '2026-01-01 00:00+00'::timestamptz, 0::float8), ('2026-01-01 00:00+00', '2026-01-01 01:00+00', 6),
                         ('2026-01-01 01:00+00', '2026-01-01 01:00+00', 6), ('2026-01-01 01:00+00', '2026-01-01 02:00+00', 10),
                         ('2026-01-01 03:00+00', '2026-01-01 03:00+00', 20), ('2026-01-01 03:00+00', '2026-01-01 04:00+00', 25)) x(d, t, v) GROUP BY d").unwrap();
        let e = err("SELECT yunbao.rollup(cs) FROM r");
        assert!(e.contains("not adjacent") && e.contains("bucket [2026-01-01T01:00:00+00:00, 2026-01-01T02:00:00+00:00) is followed by bucket [2026-01-01T03:00:00+00:00, 2026-01-01T04:00:00+00:00) (gap of 3600 s)"), "{e}");
        assert_eq!(Spi::get_one::<f64>("SELECT yunbao.delta(yunbao.rollup(cs, NULL, 'bridge')) FROM r").unwrap().unwrap(), 25.0);
        assert_eq!(Spi::get_one::<f64>("SELECT yunbao.delta(yunbao.rollup(cs, NULL, 'skip')) FROM r").unwrap().unwrap(), 15.0);
        assert_eq!(one_i64("SELECT yunbao.skipped_gaps(yunbao.rollup(cs, NULL, 'skip')) FROM r"), 1);
        // duplicate insert (batch rerun)
        let e2 = err("SELECT yunbao.rollup(cs, NULL, 'skip') FROM (SELECT cs FROM r UNION ALL SELECT cs FROM r WHERE d = '2026-01-01 01:00+00') z");
        assert!(e2.contains("overlapping counter states cannot be rolled up: readings [2026-01-01T01:00:00+00:00, 2026-01-01T02:00:00+00:00] in bucket [2026-01-01T01:00:00+00:00, 2026-01-01T02:00:00+00:00) and readings [2026-01-01T01:00:00+00:00, 2026-01-01T02:00:00+00:00]") && e2.contains("skip_identical"), "{e2}");
        assert_eq!(Spi::get_one::<f64>("SELECT yunbao.delta(yunbao.rollup(cs, 'skip_identical', 'skip')) FROM (SELECT cs FROM r UNION ALL SELECT cs FROM r WHERE d = '2026-01-01 01:00+00' UNION ALL SELECT cs FROM r WHERE d = '2026-01-01 01:00+00') z").unwrap().unwrap(), 15.0);
        assert!(err("SELECT yunbao.rollup(cs, 'nope', NULL) FROM r").contains("unknown on_overlap"));
        assert!(err("SELECT yunbao.rollup(cs, NULL, 'nope') FROM r").contains("unknown gap mode"));
        assert!(err("SELECT yunbao.counter_agg(t, 1, 'reset', NULL, tstzrange('2026-01-01','2026-01-02','[]')) FROM (VALUES ('2026-01-01 05:00'::timestamptz)) x(t)").contains("lower bound inclusive"));
        assert!(err("SELECT yunbao.counter_agg(t, 1, 'reset', NULL, tstzrange('2026-01-01 00:00+00','2026-01-01 01:00+00')) FROM (VALUES ('2026-01-01 02:00+00'::timestamptz)) x(t)").contains("outside its bucket"));
    }

    #[pg_test]
    fn t_snap_conflict_message() {
        Spi::run("SET TimeZone = 'UTC'").unwrap();
        let e = err("SELECT yunbao.counter_series_agg(t, v, 'reset', NULL, '15 minutes', '1 minute') FROM (VALUES ('2026-01-01 10:14:58+00'::timestamptz, 1::float8), ('2026-01-01 10:15:20+00', 2)) x(t, v)");
        assert!(e.contains("readings at 2026-01-01T10:14:58+00:00 and 2026-01-01T10:15:20+00:00 both snap to 2026-01-01T10:15:00+00:00 with different values (1 vs 2)"), "{e}");
        assert!(err("SELECT yunbao.counter_series_agg(t, 1, 'reset', NULL, '15 minutes', NULL) FROM (VALUES (now())) x(t)").contains("given together"));
    }

    // ---- D12: time_bucket_rs must agree row-for-row with the plpgsql reference --------------------
    #[pg_test]
    fn t_tb_rs_grid() {
        let q = "WITH x AS (SELECT generate_series('2026-01-01 00:00+00'::timestamptz, '2027-01-01 00:00+00', interval '37 minutes 13 seconds') ts),
                  w(w) AS (VALUES ('1 hour'::interval), ('1 day'), ('1 week'), ('1 month'), ('3 months'), ('1 year')),
                  z(tz) AS (VALUES ('Asia/Taipei'), ('America/New_York'), ('Europe/London'))
                 SELECT (count(*) * 1000000 + count(*) FILTER (WHERE yunbao.time_bucket_range(w, ts, tz => tz) IS DISTINCT FROM yunbao.time_bucket_range_rs(w, ts, tz => tz)
                           OR yunbao.time_bucket(w, ts, tz => tz) IS DISTINCT FROM yunbao.time_bucket_rs(w, ts, tz => tz)))::bigint
                 FROM x, w, z";
        let r = one_i64(q);
        assert_eq!(r % 1_000_000, 0, "mismatches");
        assert_eq!(r / 1_000_000, 14_123 * 18);
    }

    #[pg_test]
    fn t_tb_rs_dst() {
        Spi::run(crate::tests::DST_POINTS_SQL).unwrap();
        let n = one_i64("SELECT count(*) FROM pg_temp.dstp");
        let tr = one_i64("SELECT count(DISTINCT (tz, h)) FROM pg_temp.dstp WHERE h IS NOT NULL");
        assert!(n > 20_000 && tr >= 35, "points {n}, transitions {tr}");
        let mm = one_i64(
            "SELECT count(*) FROM pg_temp.dstp p,
               (VALUES ('15 minutes'::interval), ('1 hour'), ('1 day'), ('1 week'), ('1 month'), ('2 days 12 hours')) w(w),
               (VALUES (NULL::timestamptz), ('2001-02-03 04:05:06.789+00')) o(o)
             WHERE yunbao.time_bucket_range(w, p.ts, o, p.tz) IS DISTINCT FROM yunbao.time_bucket_range_rs(w, p.ts, o, p.tz)
                OR yunbao.time_bucket(w, p.ts, o, p.tz) IS DISTINCT FROM yunbao.time_bucket_rs(w, p.ts, o, p.tz)",
        );
        assert_eq!(mm, 0, "mismatches out of {} comparisons", n * 12);
    }

    #[pg_test]
    fn t_tb_rs_errors_and_nulls() {
        for (w, extra) in [
            ("'1 month 1 day'", ""), ("'0'", ""), ("'-1 day'", ""), ("'-1 month'", ""), ("'1 day -1 hour'", ""), ("'-15 minutes'", ""),
            ("'1 day'", ", tz => 'Mars/Olympus'"), ("'1 month'", ", tz => 'Mars/Olympus'"), ("'1 hour'", ", tz => 'Mars/Olympus'"),
            ("'1 hour'", ", origin => '2026-01-01', tz => 'Mars/Olympus'"),
            ("'1 day'", ", origin => 'infinity'"), ("'1 month'", ", origin => 'infinity'"), ("'1 hour'", ", origin => '-infinity'"),
        ] {
            let a = err(&format!("SELECT yunbao.time_bucket_range({w}, '2026-06-01 12:00+00'{extra})"));
            let b = err(&format!("SELECT yunbao.time_bucket_range_rs({w}, '2026-06-01 12:00+00'{extra})"));
            assert_eq!(a, b, "width {w} {extra}");
        }
        assert_eq!(
            err("SELECT yunbao.time_bucket('1 day', 'infinity'::timestamptz)"),
            err("SELECT yunbao.time_bucket_rs('1 day', 'infinity'::timestamptz)")
        );
        // infinite origin: PG raises its own error, so the message also matches under a translated lc_messages
        Spi::run("SET lc_messages = 'C'").unwrap();
        assert_eq!(err("SELECT yunbao.time_bucket_rs('1 month', now(), 'infinity')"), "ERROR: cannot convert infinity to integer");
        assert_eq!(err("SELECT yunbao.time_bucket_rs('1 day', now(), 'infinity')"), "ERROR: origin out of range");
        assert!(one_bool("SELECT yunbao.time_bucket_rs('1 day', '2011-12-30 10:00+00', '2001-02-03 04:05:06.789+00', 'Pacific/Apia') IS NULL"));
        assert!(one_bool("SELECT yunbao.time_bucket_rs(NULL, now()) IS NULL AND yunbao.time_bucket_rs('1 day', NULL) IS NULL AND yunbao.time_bucket_range_rs(NULL, NULL) IS NULL"));
        assert!(one_bool("SELECT yunbao.time_bucket_rs('1 day', '2026-06-01 12:00+00') = yunbao.time_bucket('1 day', '2026-06-01 12:00+00')"));
    }

    /// endpoint offsets equal is not proof: Berlin Jan -> next Jan has two transitions
    #[pg_test]
    fn t_tz_scan_berlin() {
        let j = one_text("SELECT yunbao.yb_tz_transitions('Europe/Berlin', '2026-01-15 00:00+00', '2027-01-15 00:00+00')::text");
        let v: serde_json::Value = serde_json::from_str(&j).unwrap();
        assert_eq!(v["offset_at_from_s"], v["offset_at_to_s"]);
        assert_eq!(v["transitions"].as_array().unwrap().len(), 2, "{j}");
        assert_eq!(v["path"], 2);
        let t = one_text("SELECT yunbao.yb_tz_transitions('Asia/Taipei', '2000-01-01 00:00+00', '2030-01-01 00:00+00')::text");
        let tv: serde_json::Value = serde_json::from_str(&t).unwrap();
        assert_eq!(tv["path"], 1, "{t}");
    }

    /// v0.2 call shapes with untyped literals must stay unambiguous (grid 4 args, ranges 2-3 args)
    #[pg_test]
    fn bucket_usage_literal_calls() {
        Spi::run("CREATE TEMP TABLE lit AS SELECT yunbao.counter_series_agg(t, v) s FROM (VALUES ('2026-01-01 00:00+00'::timestamptz, 0::float8), ('2026-01-01 01:00+00', 4)) z(t, v)").unwrap();
        assert_eq!(one_text("SELECT sum(usage)::text FROM lit, yunbao.bucket_usage(s, '2026-01-01 00:00+00', '2026-01-01 01:00+00', '15 minutes')"), "4");
        assert_eq!(one_text("SELECT sum(usage)::text FROM lit, yunbao.bucket_usage(s, '{\"[2026-01-01 00:00+00,2026-01-01 00:30+00)\"}')"), "2");
        assert_eq!(one_text("SELECT sum(usage)::text FROM lit, yunbao.bucket_usage(s, '{\"[2026-01-01 00:00+00,2026-01-01 00:30+00)\"}', '2 hours')"), "2");
        assert!(one_bool("SELECT bool_and(usage IS NULL) FROM lit, yunbao.bucket_usage_ranges(s, '{\"[2026-01-01 00:00+00,2026-01-01 00:30+00)\"}', '10 minutes', 'null')"));
    }

    pub const DST_POINTS_SQL: &str = "
        CREATE TEMP TABLE dstp AS
        WITH z(tz, a, b) AS (VALUES ('Asia/Taipei','1973-01-01 00:00+00'::timestamptz,'1977-01-01 00:00+00'::timestamptz),
               ('Europe/Berlin','2025-01-01 00:00+00','2028-01-01 00:00+00'), ('America/New_York','2025-01-01 00:00+00','2028-01-01 00:00+00'),
               ('Australia/Sydney','2025-01-01 00:00+00','2028-01-01 00:00+00'), ('Australia/Lord_Howe','2025-01-01 00:00+00','2028-01-01 00:00+00'),
               ('Pacific/Apia','2011-01-01 00:00+00','2013-01-01 00:00+00'), ('Africa/Casablanca','2025-01-01 00:00+00','2028-01-01 00:00+00'),
               ('UTC','2026-01-01 00:00+00','2027-01-01 00:00+00')),
        s AS (SELECT z.tz, g AS t, (g AT TIME ZONE z.tz) - (g AT TIME ZONE 'UTC') AS off FROM z, generate_series(z.a, z.b, interval '30 minutes') g),
        tr AS (SELECT tz, date_trunc('hour', t) AS h FROM (SELECT tz, t, off, lag(off) OVER (PARTITION BY tz ORDER BY t) lo FROM s) q WHERE off <> lo
               UNION ALL SELECT 'UTC', '2026-03-29 01:00+00'),
        g AS (SELECT tr.tz, tr.h, x AS ts FROM tr, generate_series(tr.h - interval '36 hours', tr.h + interval '36 hours', interval '7 minutes 30 seconds') x)
        SELECT tz, h, ts FROM g
        UNION SELECT tz, NULL, ts + d FROM g, (VALUES (interval '1 second'), (interval '-1 second'), (interval '1 microsecond'), (interval '-1 microsecond')) e(d)
          WHERE extract(minute FROM ts) IN (0, 30) AND extract(second FROM ts) = 0";
}

#[cfg(test)]
pub mod pg_test {
    pub fn setup(_options: Vec<&str>) {}

    #[must_use]
    pub fn postgresql_conf_options() -> Vec<&'static str> {
        vec![]
    }
}
