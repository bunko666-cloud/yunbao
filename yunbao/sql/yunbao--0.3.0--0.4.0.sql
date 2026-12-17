-- yunbao 0.3.0 -> 0.4.0
-- Pure additive upgrade from 0.3.0 (100% backward compatible with 0.3.0 catalog).
\echo Use "ALTER EXTENSION yunbao UPDATE TO '0.4.0'" to load this file. \quit

/* </end connected objects> */

/* <begin connected objects> */
-- src/counter.rs:516
-- yunbao::counter::counter_from_arrays
CREATE  FUNCTION "counter_from_arrays"(
	"ts" timestamp with time zone[], /* :: std :: option :: Option < pgrx :: Array < TimestampWithTimeZone > > */
	"vals" double precision[], /* :: std :: option :: Option < pgrx :: Array < f64 > > */
	"policy" TEXT DEFAULT 'reset' /* Option < & str > */
) RETURNS counter_state /* Option < counter_state > */
IMMUTABLE PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'counter_from_arrays_f8_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:19
-- icounter_state
CREATE TYPE icounter_state;

-- src/icounter.rs:19
-- yunbao::icounter::icounter_state_in
CREATE  FUNCTION "icounter_state_in"(
	"input" cstring /* Option < & '_ :: core :: ffi :: CStr > */
) RETURNS icounter_state /* Option < icounter_state > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'icounter_state_in_wrapper';

-- src/icounter.rs:19
-- yunbao::icounter::icounter_state_out
CREATE  FUNCTION "icounter_state_out"(
	"input" icounter_state /* icounter_state */
) RETURNS cstring /* :: pgrx :: ffi :: CString */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'icounter_state_out_wrapper';

-- src/icounter.rs:19
-- icounter_state
CREATE TYPE icounter_state (
	INTERNALLENGTH = variable,
	INPUT = icounter_state_in, /* yunbao::icounter::icounter_state_in */
	OUTPUT = icounter_state_out, /* yunbao::icounter::icounter_state_out */
	STORAGE = extended
);

/* </end connected objects> */

/* <begin connected objects> */
-- src/explain.rs:129
-- yunbao::explain::explain
CREATE  FUNCTION "explain"(
	"cs" icounter_state /* icounter_state */
) RETURNS jsonb /* JsonB */
STRICT STABLE PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'explain_icounter_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:573
-- yunbao::icounter::first_val
CREATE  FUNCTION "first_val"(
	"cs" icounter_state /* icounter_state */
) RETURNS bigint /* i64 */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'ifirst_val_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:567
-- yunbao::icounter::first_time
CREATE  FUNCTION "first_time"(
	"cs" icounter_state /* icounter_state */
) RETURNS timestamp with time zone /* TimestampWithTimeZone */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'ifirst_time_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:558
-- yunbao::icounter::drops
CREATE  FUNCTION "drops"(
	"cs" icounter_state /* icounter_state */
) RETURNS bigint /* i64 */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'idrops_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:653
-- yunbao::icounter::counter_from_arrays
CREATE  FUNCTION "counter_from_arrays"(
	"ts" timestamp with time zone[], /* :: std :: option :: Option < pgrx :: Array < TimestampWithTimeZone > > */
	"vals" bigint[], /* :: std :: option :: Option < pgrx :: Array < i64 > > */
	"policy" TEXT DEFAULT 'reset' /* Option < & str > */
) RETURNS icounter_state /* Option < icounter_state > */
IMMUTABLE PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'counter_from_arrays_i8_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:582
-- yunbao::icounter::bucket_range
CREATE  FUNCTION "bucket_range"(
	"cs" icounter_state /* icounter_state */
) RETURNS tstzrange /* Option < Range < TimestampWithTimeZone > > */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'ibucket_range_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:561
-- yunbao::icounter::epoch_changes
CREATE  FUNCTION "epoch_changes"(
	"cs" icounter_state /* icounter_state */
) RETURNS bigint /* i64 */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'iepoch_changes_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:545
-- yunbao::icounter::delta
CREATE  FUNCTION "delta"(
	"cs" icounter_state /* icounter_state */
) RETURNS NUMERIC /* AnyNumeric */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'idelta_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:579
-- yunbao::icounter::counter_policy
CREATE  FUNCTION "counter_policy"(
	"cs" icounter_state /* icounter_state */
) RETURNS TEXT /* String */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'icounter_policy_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:683
-- yunbao::icounter::counter_from_arrays
CREATE  FUNCTION "counter_from_arrays"(
	"ts" timestamp with time zone[], /* :: std :: option :: Option < pgrx :: Array < TimestampWithTimeZone > > */
	"vals" INT[], /* :: std :: option :: Option < pgrx :: Array < i32 > > */
	"policy" TEXT DEFAULT 'reset' /* Option < & str > */
) RETURNS icounter_state /* Option < icounter_state > */
IMMUTABLE PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'counter_from_arrays_i4_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:570
-- yunbao::icounter::last_time
CREATE  FUNCTION "last_time"(
	"cs" icounter_state /* icounter_state */
) RETURNS timestamp with time zone /* TimestampWithTimeZone */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'ilast_time_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:576
-- yunbao::icounter::last_val
CREATE  FUNCTION "last_val"(
	"cs" icounter_state /* icounter_state */
) RETURNS bigint /* i64 */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'ilast_val_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:564
-- yunbao::icounter::num_points
CREATE  FUNCTION "num_points"(
	"cs" icounter_state /* icounter_state */
) RETURNS bigint /* i64 */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'inum_points_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:551
-- yunbao::icounter::rate
CREATE  FUNCTION "rate"(
	"cs" icounter_state /* icounter_state */
) RETURNS double precision /* Option < f64 > */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'irate_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:594
-- yunbao::icounter::rollover_count
CREATE  FUNCTION "rollover_count"(
	"cs" icounter_state /* icounter_state */
) RETURNS bigint /* i64 */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'irollover_count_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:552
-- yunbao::series::bucket_time_in_range
CREATE  FUNCTION "bucket_time_in_range"(
	"s" series_state, /* Option < series_state > */
	"start" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"stop" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"width" interval, /* Option < Interval > */
	"lower" double precision DEFAULT NULL, /* Option < f64 > */
	"upper" double precision DEFAULT NULL, /* Option < f64 > */
	"method" TEXT DEFAULT 'linear', /* Option < & str > */
	"max_gap" interval DEFAULT NULL, /* Option < Interval > */
	"unit" interval DEFAULT '1 second' /* Option < Interval > */
) RETURNS TABLE (
	"bucket_start" timestamp with time zone,  /* TimestampWithTimeZone */
	"bucket_end" timestamp with time zone,  /* TimestampWithTimeZone */
	"duration" double precision,  /* Option < f64 > */
	"covered_seconds" double precision,  /* f64 */
	"gap_seconds" double precision,  /* f64 */
	"readings" bigint,  /* i64 */
	"status" TEXT  /* String */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'bucket_time_in_range_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:789
-- yunbao::series::predict_at
CREATE  FUNCTION "predict_at"(
	"s" series_state, /* Option < series_state > */
	"target_ts" timestamp with time zone /* Option < TimestampWithTimeZone > */
) RETURNS double precision /* Option < f64 > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'predict_at_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:266
-- yunbao::series::integral
CREATE  FUNCTION "integral"(
	"s" series_state, /* Option < series_state > */
	"method" TEXT DEFAULT 'linear', /* Option < & str > */
	"max_gap" interval DEFAULT NULL, /* Option < Interval > */
	"unit" interval DEFAULT '1 second' /* Option < Interval > */
) RETURNS double precision /* Option < f64 > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'integral_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:888
-- yunbao::series::bucket_ohlc
CREATE  FUNCTION "bucket_ohlc"(
	"s" series_state, /* Option < series_state > */
	"start" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"stop" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"width" interval /* Option < Interval > */
) RETURNS TABLE (
	"bucket_start" timestamp with time zone,  /* TimestampWithTimeZone */
	"bucket_end" timestamp with time zone,  /* TimestampWithTimeZone */
	"open" double precision,  /* Option < f64 > */
	"high" double precision,  /* Option < f64 > */
	"low" double precision,  /* Option < f64 > */
	"close" double precision,  /* Option < f64 > */
	"readings" bigint,  /* i64 */
	"status" TEXT  /* String */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'bucket_ohlc_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:612
-- yunbao::series::series_from_arrays
CREATE  FUNCTION "series_from_arrays"(
	"ts" timestamp with time zone[], /* :: std :: option :: Option < pgrx :: Array < TimestampWithTimeZone > > */
	"vals" double precision[] /* :: std :: option :: Option < pgrx :: Array < f64 > > */
) RETURNS series_state /* Option < series_state > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'series_from_arrays_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:307
-- yunbao::series::bucket_integral
CREATE  FUNCTION "bucket_integral"(
	"s" series_state, /* Option < series_state > */
	"start" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"stop" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"width" interval, /* Option < Interval > */
	"method" TEXT DEFAULT 'linear', /* Option < & str > */
	"max_gap" interval DEFAULT NULL, /* Option < Interval > */
	"unit" interval DEFAULT '1 second' /* Option < Interval > */
) RETURNS TABLE (
	"bucket_start" timestamp with time zone,  /* TimestampWithTimeZone */
	"bucket_end" timestamp with time zone,  /* TimestampWithTimeZone */
	"integral" double precision,  /* Option < f64 > */
	"covered_seconds" double precision,  /* f64 */
	"gap_seconds" double precision,  /* f64 */
	"readings" bigint,  /* i64 */
	"status" TEXT  /* String */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'bucket_integral_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:761
-- yunbao::series::linear_trend
CREATE  FUNCTION "linear_trend"(
	"s" series_state, /* Option < series_state > */
	"unit" interval DEFAULT '1 second' /* Option < Interval > */
) RETURNS TABLE (
	"slope" double precision,  /* f64 */
	"intercept" double precision,  /* f64 */
	"r2" double precision,  /* f64 */
	"n" bigint,  /* i64 */
	"origin_ts" timestamp with time zone  /* TimestampWithTimeZone */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'linear_trend_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:806
-- yunbao::series::lttb
CREATE  FUNCTION "lttb"(
	"s" series_state, /* Option < series_state > */
	"target_points" INT /* Option < i32 > */
) RETURNS TABLE (
	"ts" timestamp with time zone,  /* TimestampWithTimeZone */
	"val" double precision  /* f64 */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'lttb_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:591
-- yunbao::icounter::skipped_gaps
CREATE  FUNCTION "skipped_gaps"(
	"cs" icounter_state /* icounter_state */
) RETURNS bigint /* i64 */
IMMUTABLE STRICT PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'iskipped_gaps_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/state.rs:10
-- state_state
CREATE TYPE state_state;

-- src/state.rs:10
-- yunbao::state::state_state_in
CREATE  FUNCTION "state_state_in"(
	"input" cstring /* Option < & '_ :: core :: ffi :: CStr > */
) RETURNS state_state /* Option < state_state > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'state_state_in_wrapper';

-- src/state.rs:10
-- yunbao::state::state_state_out
CREATE  FUNCTION "state_state_out"(
	"input" state_state /* state_state */
) RETURNS cstring /* :: pgrx :: ffi :: CString */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'state_state_out_wrapper';

-- src/state.rs:10
-- state_state
CREATE TYPE state_state (
	INTERNALLENGTH = variable,
	INPUT = state_state_in, /* yunbao::state::state_state_in */
	OUTPUT = state_state_out, /* yunbao::state::state_state_out */
	STORAGE = extended
);

/* </end connected objects> */

/* <begin connected objects> */
-- src/state.rs:402
-- yunbao::state::state_at
CREATE  FUNCTION "state_at"(
	"s" state_state, /* Option < state_state > */
	"at" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"max_gap" interval DEFAULT NULL /* Option < Interval > */
) RETURNS TEXT /* Option < String > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'state_at_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/state.rs:216
-- yunbao::state::bucket_state_duration
CREATE  FUNCTION "bucket_state_duration"(
	"s" state_state, /* Option < state_state > */
	"start" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"stop" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"width" interval, /* Option < Interval > */
	"max_gap" interval DEFAULT NULL, /* Option < Interval > */
	"unit" interval DEFAULT '1 second' /* Option < Interval > */
) RETURNS TABLE (
	"bucket_start" timestamp with time zone,  /* TimestampWithTimeZone */
	"bucket_end" timestamp with time zone,  /* TimestampWithTimeZone */
	"state" TEXT,  /* Option < String > */
	"is_unknown" bool,  /* bool */
	"duration" double precision,  /* Option < f64 > */
	"covered_seconds" double precision,  /* f64 */
	"unknown_seconds" double precision,  /* f64 */
	"readings" bigint,  /* i64 */
	"status" TEXT  /* String */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'bucket_state_duration_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/explain.rs:112
-- yunbao::explain::explain
CREATE  FUNCTION "explain"(
	"s" state_state /* state_state */
) RETURNS jsonb /* JsonB */
STRICT STABLE PARALLEL SAFE 
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'explain_state_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/state.rs:354
-- yunbao::state::state_from_arrays
CREATE  FUNCTION "state_from_arrays"(
	"ts" timestamp with time zone[], /* :: std :: option :: Option < pgrx :: Array < TimestampWithTimeZone > > */
	"states" TEXT[] /* :: std :: option :: Option < pgrx :: Array < & str > > */
) RETURNS state_state /* Option < state_state > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'state_from_arrays_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/state.rs:154
-- yunbao::state::state_duration
CREATE  FUNCTION "state_duration"(
	"s" state_state, /* Option < state_state > */
	"max_gap" interval DEFAULT NULL, /* Option < Interval > */
	"unit" interval DEFAULT '1 second' /* Option < Interval > */
) RETURNS TABLE (
	"state" TEXT,  /* Option < String > */
	"is_unknown" bool,  /* bool */
	"duration" double precision,  /* f64 */
	"pct" double precision,  /* f64 */
	"segments" bigint  /* i64 */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'state_duration_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/state.rs:429
-- yunbao::state::state_episodes
CREATE  FUNCTION "state_episodes"(
	"s" state_state, /* Option < state_state > */
	"max_gap" interval DEFAULT NULL, /* Option < Interval > */
	"unit" interval DEFAULT '1 second' /* Option < Interval > */
) RETURNS TABLE (
	"state" TEXT,  /* Option < String > */
	"is_unknown" bool,  /* bool */
	"start_ts" timestamp with time zone,  /* TimestampWithTimeZone */
	"end_ts" timestamp with time zone,  /* TimestampWithTimeZone */
	"duration" double precision,  /* f64 */
	"readings" bigint  /* i64 */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'state_episodes_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:527
-- yunbao::series::time_in_range
CREATE  FUNCTION "time_in_range"(
	"s" series_state, /* Option < series_state > */
	"lower" double precision DEFAULT NULL, /* Option < f64 > */
	"upper" double precision DEFAULT NULL, /* Option < f64 > */
	"method" TEXT DEFAULT 'linear', /* Option < & str > */
	"max_gap" interval DEFAULT NULL, /* Option < Interval > */
	"unit" interval DEFAULT '1 second' /* Option < Interval > */
) RETURNS double precision /* Option < f64 > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'time_in_range_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:288
-- yunbao::series::time_weighted_avg
CREATE  FUNCTION "time_weighted_avg"(
	"s" series_state, /* Option < series_state > */
	"method" TEXT DEFAULT 'linear', /* Option < & str > */
	"max_gap" interval DEFAULT NULL /* Option < Interval > */
) RETURNS double precision /* Option < f64 > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'time_weighted_avg_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:988
-- yunbao::series::time_weighted_stats
CREATE  FUNCTION "time_weighted_stats"(
	"s" series_state, /* Option < series_state > */
	"method" TEXT DEFAULT 'linear', /* Option < & str > */
	"max_gap" interval DEFAULT NULL /* Option < Interval > */
) RETURNS TABLE (
	"twa" double precision,  /* Option < f64 > */
	"stddev" double precision,  /* Option < f64 > */
	"min_val" double precision,  /* f64 */
	"max_val" double precision,  /* f64 */
	"open_val" double precision,  /* f64 */
	"close_val" double precision,  /* f64 */
	"covered_seconds" double precision,  /* f64 */
	"gap_seconds" double precision,  /* f64 */
	"readings" bigint  /* i64 */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'time_weighted_stats_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:683
-- yunbao::series::value_at
CREATE  FUNCTION "value_at"(
	"s" series_state, /* Option < series_state > */
	"at" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"method" TEXT DEFAULT 'locf', /* Option < & str > */
	"max_gap" interval DEFAULT NULL /* Option < Interval > */
) RETURNS double precision /* Option < f64 > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'value_at_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/series.rs:698
-- yunbao::series::values_at
CREATE  FUNCTION "values_at"(
	"s" series_state, /* Option < series_state > */
	"ats" timestamp with time zone[], /* :: std :: option :: Option < pgrx :: Array < TimestampWithTimeZone > > */
	"method" TEXT DEFAULT 'locf', /* Option < & str > */
	"max_gap" interval DEFAULT NULL /* Option < Interval > */
) RETURNS TABLE (
	"ts" timestamp with time zone,  /* TimestampWithTimeZone */
	"val" double precision  /* Option < f64 > */
)
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'values_at_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:217
-- yunbao::icounter::yb_i4counter_trans
CREATE  FUNCTION "yb_i4counter_trans"(
	"st" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"v" INT /* Option < i32 > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_i4counter_trans_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:221
-- yunbao::icounter::yb_i4counter_trans_p
CREATE  FUNCTION "yb_i4counter_trans_p"(
	"st" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"v" INT, /* Option < i32 > */
	"p" TEXT /* Option < & str > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_i4counter_trans_p_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:225
-- yunbao::icounter::yb_i4counter_trans_pe
CREATE  FUNCTION "yb_i4counter_trans_pe"(
	"st" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"v" INT, /* Option < i32 > */
	"p" TEXT, /* Option < & str > */
	"ep" bigint /* Option < i64 > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_i4counter_trans_pe_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:229
-- yunbao::icounter::yb_i4counter_trans_peb
CREATE  FUNCTION "yb_i4counter_trans_peb"(
	"st" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"v" INT, /* Option < i32 > */
	"p" TEXT, /* Option < & str > */
	"ep" bigint, /* Option < i64 > */
	"b" tstzrange /* Option < Range < TimestampWithTimeZone > > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_i4counter_trans_peb_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:234
-- yunbao::icounter::yb_icounter_combine
CREATE  FUNCTION "yb_icounter_combine"(
	"a" internal, /* Option < Internal > */
	"b" internal /* Option < Internal > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_combine_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:265
-- yunbao::icounter::yb_icounter_deserial
CREATE  FUNCTION "yb_icounter_deserial"(
	"bytes" bytea, /* & [u8] */
	"_dummy" internal /* Internal */
) RETURNS internal /* Internal */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_deserial_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:301
-- yunbao::icounter::yb_icounter_final
CREATE  FUNCTION "yb_icounter_final"(
	"state" internal /* Option < Internal > */
) RETURNS icounter_state /* Option < icounter_state > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_final_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:424
-- yunbao::icounter::yb_icounter_rollup_combine
CREATE  FUNCTION "yb_icounter_rollup_combine"(
	"a" internal, /* Option < Internal > */
	"b" internal /* Option < Internal > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_rollup_combine_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:452
-- yunbao::icounter::yb_icounter_rollup_deserial
CREATE  FUNCTION "yb_icounter_rollup_deserial"(
	"bytes" bytea, /* & [u8] */
	"_dummy" internal /* Internal */
) RETURNS internal /* Internal */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_rollup_deserial_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:459
-- yunbao::icounter::yb_icounter_rollup_final
CREATE  FUNCTION "yb_icounter_rollup_final"(
	"state" internal /* Option < Internal > */
) RETURNS icounter_state /* Option < icounter_state > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_rollup_final_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:447
-- yunbao::icounter::yb_icounter_rollup_serial
CREATE  FUNCTION "yb_icounter_rollup_serial"(
	"state" internal /* Internal */
) RETURNS bytea /* Vec < u8 > */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_rollup_serial_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:416
-- yunbao::icounter::yb_icounter_rollup_trans
CREATE  FUNCTION "yb_icounter_rollup_trans"(
	"st" internal, /* Option < Internal > */
	"cs" icounter_state /* Option < icounter_state > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_rollup_trans_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:420
-- yunbao::icounter::yb_icounter_rollup_trans2
CREATE  FUNCTION "yb_icounter_rollup_trans2"(
	"st" internal, /* Option < Internal > */
	"cs" icounter_state, /* Option < icounter_state > */
	"ov" TEXT, /* Option < & str > */
	"gm" TEXT /* Option < & str > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_rollup_trans2_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:259
-- yunbao::icounter::yb_icounter_serial
CREATE  FUNCTION "yb_icounter_serial"(
	"state" internal /* Internal */
) RETURNS bytea /* Vec < u8 > */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_serial_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:175
-- yunbao::icounter::yb_icounter_trans
CREATE  FUNCTION "yb_icounter_trans"(
	"st" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"v" bigint /* Option < i64 > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_trans_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:179
-- yunbao::icounter::yb_icounter_trans_p
CREATE  FUNCTION "yb_icounter_trans_p"(
	"st" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"v" bigint, /* Option < i64 > */
	"p" TEXT /* Option < & str > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_trans_p_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:183
-- yunbao::icounter::yb_icounter_trans_pe
CREATE  FUNCTION "yb_icounter_trans_pe"(
	"st" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"v" bigint, /* Option < i64 > */
	"p" TEXT, /* Option < & str > */
	"ep" bigint /* Option < i64 > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_trans_pe_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:187
-- yunbao::icounter::yb_icounter_trans_peb
CREATE  FUNCTION "yb_icounter_trans_peb"(
	"st" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"v" bigint, /* Option < i64 > */
	"p" TEXT, /* Option < & str > */
	"ep" bigint, /* Option < i64 > */
	"b" tstzrange /* Option < Range < TimestampWithTimeZone > > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_trans_peb_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/icounter.rs:191
-- yunbao::icounter::yb_icounter_trans_roll
CREATE  FUNCTION "yb_icounter_trans_roll"(
	"st" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"v" bigint, /* Option < i64 > */
	"p" TEXT, /* Option < & str > */
	"ep" bigint, /* Option < i64 > */
	"b" tstzrange, /* Option < Range < TimestampWithTimeZone > > */
	"rmax" bigint, /* Option < i64 > */
	"rstep" bigint, /* Option < i64 > */
	"rnm" bigint, /* Option < i64 > */
	"rnz" bigint /* Option < i64 > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_icounter_trans_roll_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/state.rs:84
-- yunbao::state::yb_state_combine
CREATE  FUNCTION "yb_state_combine"(
	"a" internal, /* Option < Internal > */
	"b" internal /* Option < Internal > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_state_combine_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/state.rs:112
-- yunbao::state::yb_state_deserial
CREATE  FUNCTION "yb_state_deserial"(
	"bytes" bytea, /* & [u8] */
	"_dummy" internal /* Internal */
) RETURNS internal /* Internal */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_state_deserial_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/state.rs:119
-- yunbao::state::yb_state_final
CREATE  FUNCTION "yb_state_final"(
	"state" internal /* Option < Internal > */
) RETURNS state_state /* Option < state_state > */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_state_final_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/state.rs:106
-- yunbao::state::yb_state_serial
CREATE  FUNCTION "yb_state_serial"(
	"state" internal /* Internal */
) RETURNS bytea /* Vec < u8 > */
IMMUTABLE STRICT PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_state_serial_wrapper';

/* </end connected objects> */

/* <begin connected objects> */
-- src/state.rs:56
-- yunbao::state::yb_state_trans
CREATE  FUNCTION "yb_state_trans"(
	"state" internal, /* Option < Internal > */
	"ts" timestamp with time zone, /* Option < TimestampWithTimeZone > */
	"val" TEXT /* Option < & str > */
) RETURNS internal /* Internal */
IMMUTABLE PARALLEL SAFE
LANGUAGE c /* Rust */
AS 'MODULE_PATHNAME', 'yb_state_trans_wrapper';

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

-- state_agg -----------------------------------------------------------------
CREATE AGGREGATE state_agg(ts timestamptz, state text) (
    SFUNC = yb_state_trans, STYPE = internal, FINALFUNC = yb_state_final,
    COMBINEFUNC = yb_state_combine, SERIALFUNC = yb_state_serial,
    DESERIALFUNC = yb_state_deserial, PARALLEL = SAFE);

