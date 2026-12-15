//! yunbao (雲豹): time-series aggregates for PostgreSQL. v0.1 prototype.
//! Clean-room: designed from documented behaviour only (see docs/DESIGN.md).
use pgrx::prelude::*;

::pgrx::pg_module_magic!(name, version);

pub mod argminmax;
pub mod counter;
pub mod points;
pub mod quality;
pub mod series;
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
CREATE AGGREGATE rollup(counter_state) (
    SFUNC = yb_counter_rollup_trans, STYPE = internal, FINALFUNC = yb_counter_rollup_final,
    COMBINEFUNC = yb_counter_rollup_combine, SERIALFUNC = yb_counter_rollup_serial,
    DESERIALFUNC = yb_counter_rollup_deserial, PARALLEL = SAFE);
-- series / resample ---------------------------------------------------------
CREATE AGGREGATE series_agg(ts timestamptz, value double precision) (
    SFUNC = yb_points_trans, STYPE = internal, FINALFUNC = yb_series_final,
    COMBINEFUNC = yb_points_combine, SERIALFUNC = yb_points_serial,
    DESERIALFUNC = yb_points_deserial, PARALLEL = SAFE);
-- quality -------------------------------------------------------------------
CREATE AGGREGATE quality_agg(ts timestamptz, value double precision, max_gap interval, spike_threshold double precision) (
    SFUNC = yb_quality_trans, STYPE = internal, FINALFUNC = yb_quality_final,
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
CREATE FUNCTION bucket_usage(s counter_series_state, buckets tstzrange[], max_gap interval DEFAULT NULL)
RETURNS TABLE (idx int, bucket_start timestamptz, bucket_end timestamptz, usage double precision,
               readings bigint, max_span_seconds double precision, status text)
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT * FROM yunbao.yb_bucket_usage_arrays(s,
    ARRAY(SELECT CASE WHEN isempty(b) OR lower_inf(b) THEN NULL ELSE lower(b) END FROM unnest(buckets) WITH ORDINALITY u(b, o) ORDER BY o),
    ARRAY(SELECT CASE WHEN isempty(b) OR upper_inf(b) THEN NULL ELSE upper(b) END FROM unnest(buckets) WITH ORDINALITY u(b, o) ORDER BY o),
    max_gap)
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
}

#[cfg(test)]
pub mod pg_test {
    pub fn setup(_options: Vec<&str>) {}

    #[must_use]
    pub fn postgresql_conf_options() -> Vec<&'static str> {
        vec![]
    }
}
