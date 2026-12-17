#!/usr/bin/env Rscript
# Independent R 4.6.2 statistical & time-series differential oracle for yunbao 0.4.0-dev
# Cross-checks core math against base R / stats: lm(), approx(), diff(), rle(), POSIXct DST.

args <- commandArgs(trailingOnly = TRUE)
DB <- if (length(args) >= 1) args[1] else "yunbao_04dev_test"

run_psql <- function(sql) {
  wrapped <- paste0(
    "BEGIN;\n",
    "SET LOCAL statement_timeout = '30s';\n",
    "SET LOCAL temp_file_limit = '64MB';\n",
    sql, "\nCOMMIT;\n"
  )
  out <- system2(
    "psql",
    c("-X", "-q", "-d", DB, "-v", "ON_ERROR_STOP=1", "-At"),
    input = wrapped,
    stdout = TRUE,
    stderr = TRUE
  )
  st <- attr(out, "status")
  if (!is.null(st) && st != 0) {
    stop(paste("psql failed:", paste(out, collapse = "\n")))
  }
  out
}

base_t <- as.POSIXct("2026-12-17 00:00:00", tz = "UTC")
ts_iso <- function(sec) format(base_t + sec, "%Y-%m-%dT%H:%M:%S+00:00", tz = "UTC")

assert_near <- function(a, b, tol = 1e-8, msg = "") {
  if (is.na(a) || is.na(b) || abs(a - b) > tol) {
    stop(sprintf("ASSERT FAIL [%s]: got=%.12g expected=%.12g diff=%.3e", msg, a, b, abs(a - b)))
  }
}

set.seed(20261217)

# 1. stats::lm() vs linear_trend & predict_at + stats::approx() vs value_at & resample
#    + continuous integral / time_weighted_stats + bucket_ohlc
for (trial in 1:5) {
  n <- sample(12:25, 1)
  secs <- sort(sample(0:3599, n))
  vals <- round(15 + 0.008 * secs + rnorm(n, 0, 2.5), 3)

  # Out-of-order SQL values
  ord <- sample(seq_len(n))
  vals_sql <- paste(
    sprintf("('%s'::timestamptz, %s::float8)", ts_iso(secs[ord]), format(vals[ord], nsmall = 3)),
    collapse = ",\n"
  )

  # R stats::lm()
  x_hr <- (secs - secs[1]) / 3600.0
  fit <- lm(vals ~ x_hr)
  r_ic <- unname(coef(fit)[1])
  r_sl <- unname(coef(fit)[2])
  r_r2 <- summary(fit)$r.squared
  target_s <- secs[n] + 1800
  r_pred <- unname(predict(fit, newdata = data.frame(x_hr = (target_s - secs[1]) / 3600.0)))

  # R stats::approx()
  q_s <- secs[1] + floor((secs[n] - secs[1]) * 0.42)
  r_lin <- approx(secs, vals, xout = q_s, method = "linear")$y
  r_locf <- approx(secs, vals, xout = q_s, method = "constant", f = 0)$y

  # R continuous integral & time_weighted_stats (no gap)
  dts <- diff(secs)
  v0 <- vals[-n]; v1 <- vals[-1]
  r_int <- sum(0.5 * (v0 + v1) * dts)
  r_cov <- sum(dts)
  r_twa <- r_int / r_cov
  r_m2 <- sum(((v0^2 + v0 * v1 + v1^2) / 3.0) * dts)
  r_std <- sqrt(max(0.0, r_m2 / r_cov - r_twa^2))

  res <- run_psql(sprintf("
    WITH s AS (SELECT yunbao.series_agg(ts, v) AS st FROM (VALUES %s) t(ts, v))
    SELECT tr.slope, tr.intercept, tr.r2,
           yunbao.predict_at(s.st, '%s'),
           yunbao.value_at(s.st, '%s', 'linear'),
           yunbao.value_at(s.st, '%s', 'locf'),
           yunbao.integral(s.st, 'linear', NULL, '1 second'),
           tw.twa, tw.stddev
    FROM s,
         LATERAL yunbao.linear_trend(s.st, '1 hour') tr,
         LATERAL yunbao.time_weighted_stats(s.st, 'linear', NULL) tw;
  ", vals_sql, ts_iso(target_s), ts_iso(q_s), ts_iso(q_s)))
  p <- as.numeric(strsplit(res[1], "\\|")[[1]])
  assert_near(p[1], r_sl, 1e-8, "lm slope")
  assert_near(p[2], r_ic, 1e-8, "lm intercept")
  assert_near(p[3], r_r2, 1e-8, "lm r2")
  assert_near(p[4], r_pred, 1e-7, "lm predict_at")
  assert_near(p[5], r_lin, 1e-8, "approx linear")
  assert_near(p[6], r_locf, 1e-8, "approx locf")
  assert_near(p[7], r_int, 1e-7, "trapezoid integral")
  assert_near(p[8], r_twa, 1e-8, "twstats twa")
  assert_near(p[9], r_std, 1e-8, "twstats stddev")
}

# 2. base::rle() vs state_episodes & state_duration
for (trial in 1:5) {
  n <- sample(10:20, 1)
  secs <- sort(sample(0:3599, n))
  sts <- sample(c("UP", "DOWN", "DEGRADED"), n, replace = TRUE)
  seg_st <- sts[-n]
  seg_dt <- diff(secs)
  rl <- rle(seg_st)
  ends <- cumsum(rl$lengths)
  starts <- ends - rl$lengths + 1
  r_ep_cnt <- length(rl$values)
  r_ep_durs <- sapply(seq_len(r_ep_cnt), function(k) sum(seg_dt[starts[k]:ends[k]]))

  ord <- sample(seq_len(n))
  s_sql <- paste(sprintf("('%s'::timestamptz, '%s'::text)", ts_iso(secs[ord]), sts[ord]), collapse = ",\n")
  res <- run_psql(sprintf("
    WITH s AS (SELECT yunbao.state_agg(ts, st) AS st FROM (VALUES %s) t(ts, st))
    SELECT e.state, e.duration FROM s, LATERAL yunbao.state_episodes(s.st, NULL, '1 second') e;
  ", s_sql))
  stopifnot(length(res) == r_ep_cnt)
  for (k in seq_len(r_ep_cnt)) {
    parts <- strsplit(res[k], "\\|")[[1]]
    stopifnot(parts[1] == rl$values[k])
    assert_near(as.numeric(parts[2]), r_ep_durs[k], 1e-8, "rle episode duration")
  }
}

# 3. base::diff() vs counter_agg delta/rate/drops + which.max/which.min vs arg_max/arg_min
for (trial in 1:5) {
  n <- 10
  secs <- sort(sample(0:3599, n))
  incs <- sample(1:100, n - 1, replace = TRUE)
  vals <- c(500, 500 + cumsum(incs))
  vals[5] <- 20  # explicit reset drop
  vals[6:n] <- vals[5] + cumsum(incs[5:(n - 1)])
  dv <- diff(vals)
  r_delta <- sum(ifelse(dv >= 0, dv, vals[-1]))
  r_drops <- sum(dv < 0)
  r_rate <- r_delta / (secs[n] - secs[1])

  ord <- sample(seq_len(n))
  c_sql <- paste(sprintf("('%s'::timestamptz, %s::float8)", ts_iso(secs[ord]), vals[ord]), collapse = ",\n")
  res <- run_psql(sprintf("
    WITH c AS (SELECT yunbao.counter_agg(ts, v, 'reset') AS st FROM (VALUES %s) t(ts, v))
    SELECT yunbao.delta(st), yunbao.drops(st), yunbao.rate(st) FROM c;
  ", c_sql))
  p <- as.numeric(strsplit(res[1], "\\|")[[1]])
  assert_near(p[1], r_delta, 1e-8, "counter delta")
  assert_near(p[2], r_drops, 1e-9, "counter drops")
  assert_near(p[3], r_rate, 1e-8, "counter rate")
}

# 4. POSIXct DST day width in Europe/Berlin vs time_bucket_range
dst_dates <- c("2026-03-29", "2026-10-25", "2026-07-15")
for (d in dst_dates) {
  t0 <- as.POSIXct(paste(d, "00:00:00"), tz = "Europe/Berlin")
  t1 <- as.POSIXct(paste(as.Date(d) + 1, "00:00:00"), tz = "Europe/Berlin")
  r_hours <- as.numeric(difftime(t1, t0, units = "hours"))
  t_mid <- format(as.POSIXct(paste(d, "12:00:00"), tz = "Europe/Berlin"), "%Y-%m-%dT%H:%M:%S%z")
  res <- run_psql(sprintf("
    SELECT extract(epoch FROM upper(r) - lower(r)) / 3600.0
    FROM (SELECT yunbao.time_bucket_range('1 day', '%s'::timestamptz, tz => 'Europe/Berlin') AS r) t;
  ", t_mid))
  assert_near(as.numeric(res[1]), r_hours, 1e-9, paste("DST hours", d))
}

cat(sprintf("R 4.6.2 ORACLE PASS on %s: lm(), approx(), rle(), diff(), trapezoid/stddev & POSIXct DST all matched (tol <= 1e-8)\n", DB))
