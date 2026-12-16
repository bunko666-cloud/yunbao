-- yunbao 0.2.0 -> 0.3.0
-- Upgrade only from 0.2.0. 0.1.0 is not supported.
-- The tstzrange[] on_gap overload is named bucket_usage_ranges; no alias keeps the old name.
\echo Use "ALTER EXTENSION yunbao UPDATE TO '0.3.0'" to load this file. \quit


-- Return types of bucket_usage gained unknown_seconds and rollover_count, so drop and recreate.
DROP FUNCTION yunbao.bucket_usage(yunbao.counter_series_state, tstzrange[], interval);

-- These gained an on_gap argument. Drop the 0.2 signatures so calls do not stay on the old functions.
DROP FUNCTION yunbao.bucket_usage(yunbao.counter_series_state, timestamptz, timestamptz, interval, interval);
DROP FUNCTION yunbao.bucket_demand(yunbao.counter_series_state, timestamptz, timestamptz, interval, interval);
DROP FUNCTION yunbao.yb_bucket_usage_arrays(yunbao.counter_series_state, timestamptz[], timestamptz[], interval);

CREATE  FUNCTION "bucket_demand"(
	"s" counter_series_state, /* counter_series_state */
	"start" timestamp with time zone, /* TimestampWithTimeZone */
	"stop" timestamp with time zone, /* TimestampWithTimeZone */
	"width" interval DEFAULT '15 minutes', /* Interval */
	"max_gap" interval DEFAULT NULL, /* Option < Interval > */
	"on_gap" TEXT DEFAULT 'interpolate' /* Option < & str > */
) RETURNS TABLE (
	"bucket_start" timestamp with time zone,  /* TimestampWithTimeZone */
	"bucket_end" timestamp with time zone,  /* TimestampWithTimeZone */
	"demand" double precision,  /* Option < f64 > */
	"status" TEXT  /* String */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'bucket_demand_wrapper';

CREATE  FUNCTION "bucket_usage"(
	"s" counter_series_state, /* counter_series_state */
	"start" timestamp with time zone, /* TimestampWithTimeZone */
	"stop" timestamp with time zone, /* TimestampWithTimeZone */
	"width" interval, /* Interval */
	"max_gap" interval DEFAULT NULL, /* Option < Interval > */
	"on_gap" TEXT DEFAULT 'interpolate' /* Option < & str > */
) RETURNS TABLE (
	"bucket_start" timestamp with time zone,  /* TimestampWithTimeZone */
	"bucket_end" timestamp with time zone,  /* TimestampWithTimeZone */
	"usage" double precision,  /* Option < f64 > */
	"readings" bigint,  /* i64 */
	"max_span_seconds" double precision,  /* Option < f64 > */
	"unknown_seconds" double precision,  /* Option < f64 > */
	"rollover_count" bigint,  /* i64 */
	"status" TEXT  /* String */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'bucket_usage_wrapper';

CREATE  FUNCTION "yb_bucket_usage_arrays"(
	"s" counter_series_state, /* counter_series_state */
	"starts" timestamp with time zone[], /* Vec < Option < TimestampWithTimeZone > > */
	"ends" timestamp with time zone[], /* Vec < Option < TimestampWithTimeZone > > */
	"max_gap" interval, /* Option < Interval > */
	"on_gap" TEXT /* Option < & str > */
) RETURNS TABLE (
	"idx" INT,  /* i32 */
	"bucket_start" timestamp with time zone,  /* TimestampWithTimeZone */
	"bucket_end" timestamp with time zone,  /* TimestampWithTimeZone */
	"usage" double precision,  /* Option < f64 > */
	"readings" bigint,  /* i64 */
	"max_span_seconds" double precision,  /* Option < f64 > */
	"unknown_seconds" double precision,  /* Option < f64 > */
	"rollover_count" bigint,  /* i64 */
	"status" TEXT  /* String */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_bucket_usage_arrays_wrapper';

CREATE  FUNCTION "bucket_range"(
	"cs" counter_state /* counter_state */
) RETURNS tstzrange /* Option < Range < TimestampWithTimeZone > > */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'bucket_range_wrapper';

CREATE  FUNCTION "explain"(
	"cs" counter_state /* counter_state */
) RETURNS jsonb /* JsonB */
STRICT STABLE PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'explain_counter_wrapper';

CREATE  FUNCTION "explain"(
	"s" counter_series_state /* counter_series_state */
) RETURNS jsonb /* JsonB */
STRICT STABLE PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'explain_counter_series_wrapper';

CREATE  FUNCTION "explain"(
	"s" series_state /* series_state */
) RETURNS jsonb /* JsonB */
STRICT STABLE PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'explain_series_wrapper';

CREATE  FUNCTION "rollover_count"(
	"cs" counter_state /* counter_state */
) RETURNS bigint /* i64 */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'rollover_count_wrapper';

CREATE  FUNCTION "skipped_gaps"(
	"cs" counter_state /* counter_state */
) RETURNS bigint /* i64 */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'skipped_gaps_wrapper';

CREATE  FUNCTION "snap_outliers"(
	"s" counter_series_state /* counter_series_state */
) RETURNS bigint /* i64 */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'snap_outliers_wrapper';

CREATE  FUNCTION "time_bucket_range_rs"(
	"width" interval, /* Option < Interval > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"origin" timestamp with time zone DEFAULT NULL, /* Option < TimestampWithTimeZone > */
	"tz" TEXT DEFAULT NULL /* Option < & str > */
) RETURNS tstzrange /* Option < Range < TimestampWithTimeZone > > */
STABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'time_bucket_range_rs_wrapper';

CREATE  FUNCTION "time_bucket_rs"(
	"width" interval, /* Option < Interval > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"origin" timestamp with time zone DEFAULT NULL, /* Option < TimestampWithTimeZone > */
	"tz" TEXT DEFAULT NULL /* Option < & str > */
) RETURNS timestamp with time zone /* Option < TimestampWithTimeZone > */
STABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'time_bucket_rs_wrapper';

CREATE  FUNCTION "yb_counter_rollup_trans2"(
	"state" internal, /* Option < Internal > */
	"cs" counter_state, /* Option < counter_state > */
	"on_overlap" TEXT, /* Option < & str > */
	"gap" TEXT /* Option < & str > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_counter_rollup_trans2_wrapper';

CREATE  FUNCTION "yb_counter_series_trans_snap"(
	"state" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"value" double precision, /* Option < f64 > */
	"policy" TEXT, /* Option < & str > */
	"epoch" bigint, /* Option < i64 > */
	"snap" interval, /* Option < Interval > */
	"snap_tolerance" interval /* Option < Interval > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_counter_series_trans_snap_wrapper';

CREATE  FUNCTION "yb_counter_series_trans_roll"(
	"state" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"value" double precision, /* Option < f64 > */
	"policy" TEXT, /* Option < & str > */
	"epoch" bigint, /* Option < i64 > */
	"snap" interval, /* Option < Interval > */
	"snap_tolerance" interval, /* Option < Interval > */
	"rollover_max" double precision, /* Option < f64 > */
	"rollover_step" double precision, /* Option < f64 > */
	"rollover_near_max" double precision, /* Option < f64 > */
	"rollover_near_zero" double precision /* Option < f64 > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_counter_series_trans_roll_wrapper';

CREATE  FUNCTION "yb_counter_trans_peb"(
	"state" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"value" double precision, /* Option < f64 > */
	"policy" TEXT, /* Option < & str > */
	"epoch" bigint, /* Option < i64 > */
	"bucket" tstzrange /* Option < Range < TimestampWithTimeZone > > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_counter_trans_peb_wrapper';

CREATE  FUNCTION "yb_counter_trans_roll"(
	"state" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"value" double precision, /* Option < f64 > */
	"policy" TEXT, /* Option < & str > */
	"epoch" bigint, /* Option < i64 > */
	"bucket" tstzrange, /* Option < Range < TimestampWithTimeZone > > */
	"rollover_max" double precision, /* Option < f64 > */
	"rollover_step" double precision, /* Option < f64 > */
	"rollover_near_max" double precision, /* Option < f64 > */
	"rollover_near_zero" double precision /* Option < f64 > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_counter_trans_roll_wrapper';

CREATE  FUNCTION "yb_quality_trans_m"(
	"state" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"value" double precision, /* Option < f64 > */
	"max_gap" interval, /* Option < Interval > */
	"spike_threshold" double precision, /* Option < f64 > */
	"spike_mode" TEXT /* Option < & str > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_quality_trans_m_wrapper';

CREATE  FUNCTION "yb_tz_transitions"(
	"tz" TEXT, /* & str */
	"from" timestamp with time zone, /* TimestampWithTimeZone */
	"to" timestamp with time zone /* TimestampWithTimeZone */
) RETURNS jsonb /* JsonB */
STRICT STABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_tz_transitions_wrapper';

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

CREATE AGGREGATE quality_agg(ts timestamptz, value double precision, max_gap interval, spike_threshold double precision, spike_mode text) (
    SFUNC = yb_quality_trans_m, STYPE = internal, FINALFUNC = yb_quality_final,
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

