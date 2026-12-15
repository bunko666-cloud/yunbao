//! yunbao (雲豹): time-series aggregates for PostgreSQL. v0.1 prototype.
//! Clean-room: designed from documented behaviour only (see docs/DESIGN.md).
use pgrx::prelude::*;

::pgrx::pg_module_magic!(name, version);

pub mod argminmax;
pub mod counter;
pub mod points;
pub mod quality;
pub mod series;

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
