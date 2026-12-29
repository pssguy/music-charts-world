# One failed market must not stop the others, and must never reach their numbers.
source("scripts/fetch_validate.R")
CHART_VALIDATION$period_refresh_wait_seconds <- 0
CODES <- toupper(WORLD_MUSIC_WATCH_COUNTRIES)
WEEK <- "2026-12-24"

chart <- function(code, period = WEEK) tibble(
  country_code = code, rank = 1:200, title = c("NA", paste("Title", 2:200)), artist = "Artist, \"Quoted\"",
  change = "=", weeks = 1L, peak = 1L, peak_count = 1L, streams = 1000, streams_change = -5,
  total_streams = 3456789012, track_id = sprintf("%022d", 1:200),
  track_url = paste0("https://open.spotify.com/track/", track_id), source_url = kworb_chart_url(code),
  chart_period = as.Date(period), fetched_at = "2026-12-26T01:00:00Z",
  raw_rank = as.character(1:200), raw_change = "=", raw_artist_title = "Artist - Title")

# Failures go through the real validator with a real duplicate, as AT did.
source_with <- function(failing = character(), period = WEEK) function(country_code, ...) {
  code <- toupper(country_code)
  data <- chart(code, period)
  if (code %in% failing) data$track_id[43] <- data$track_id[1]
  checked <- validate_chart(data, 200L, 0L)
  list(country_code = code, status = if (checked$valid) "success" else "failed",
       source_url = kworb_chart_url(code), chart_period = as.Date(period),
       fetched_at = "2026-12-26T01:00:00Z", attempts = 1L, attempt_history = list(), data = data,
       errors = checked$errors, warnings = checked$warnings,
       failure_type = if (checked$valid) NULL else "data_integrity", parser_failure_rate = 0)
}
run_with <- function(failing = character(), period = WEEK) suppressMessages(fetch_chart_run(
  CODES, fetch_country = source_with(failing, period), sleep = function(x) NULL, fail_on_error = FALSE))
national <- setdiff(CODES, "IN")

# Thresholds, including both boundaries.
expected <- list(
  list(0, "pass", "none"), list(1, "partial", "warn"), list(3, "partial", "warn"),
  list(4, "partial", "red"), list(10, "partial", "red"), list(11, "fail", "block"))
for (case in expected) {
  run <- run_with(head(national, case[[1]]))
  stopifnot(run$validation_status == case[[2]], run$failure_level == case[[3]],
            length(run$affected_markets) == case[[1]],
            nrow(run$charts) == (55L - case[[1]]) * 200L)
}
run <- run_with("GLOBAL")
stopifnot(run$validation_status == "fail", run$failure_level == "block")
policy <- PUBLICATION_POLICY
policy$block_publication_from_failed_markets <- 6L
stopifnot(classify_failure_level(6L, TRUE, policy) == "block", classify_failure_level(5L, TRUE, policy) == "red")

# The error names the track, title and both ranks.
at <- run_with("AT")
stopifnot(identical(at$affected_markets, "AT"), !"AT" %in% at$charts$country_code,
  identical(at$results$AT$errors, paste0("Duplicate track IDs occur within the displayed chart: ",
    sprintf("%022d", 1), " \"NA\" / \"Title 43\" at ranks 1 and 43.")))

# Previous chart: newest valid week, original values, own date.
history <- tempfile("history-")
for (week in c("2026-12-10", "2026-12-17")) write_chart_history(run_with(period = week), history)
filled <- attach_previous_charts(at, history)
stopifnot(identical(filled$stale_periods, c(AT = "2026-12-17")), nrow(filled$stale_charts) == 200L,
  identical(filled$stale_charts$title[1:2], c("NA", "Title 2")),
  filled$stale_charts$artist[[1]] == "Artist, \"Quoted\"", filled$stale_charts$change[[1]] == "=",
  all(filled$stale_charts$total_streams == 3456789012),
  identical(filled$charts, at$charts), filled$validation_status == "partial")
# An unusable stored week is skipped; no history at all leaves the market empty.
writeLines("broken", file.path(history, "chart_period=2026-12-17", "charts.csv.gz"))
stopifnot(identical(suppressWarnings(suppressMessages(attach_previous_charts(at, history)))$stale_periods,
                    c(AT = "2026-12-10")))
stopifnot(!length(attach_previous_charts(at, tempfile())$stale_periods))
unlink(file.path(history, "chart_period=2026-12-17"), recursive = TRUE)
write_chart_history(run_with(period = "2026-12-17"), history)

# The real entry point: exit code, report, workflow outputs and stored history.
real_fetch <- fetch_kworb_country
output <- tempfile("output-")
github_output <- tempfile()
Sys.setenv(GITHUB_OUTPUT = github_output)
fetch_kworb_country <- source_with("AT")
stopifnot(suppressMessages(fetch_validate_main(output, history)) == 0L)
report <- jsonlite::read_json(file.path(output, "validation-report.json"))
failure <- report$market_failures[[1]]
stopifnot(report$validation$status == "partial", length(report$market_failures) == 1L,
          failure$code == "AT", failure$failure_type == "data_integrity",
          failure$shown_chart_period == "2026-12-17", grepl("ranks 1 and 43", failure$errors[[1]]))
lines <- readLines(github_output)
json <- sub("^market_failures=", "", grep("^market_failures=", lines, value = TRUE))
stopifnot("validation_status=partial" %in% lines, "failure_level=warn" %in% lines,
          jsonlite::fromJSON(json, simplifyVector = FALSE)[[1]]$shown_chart_period == "2026-12-17")
saved <- readRDS(file.path(output, "chart-run.rds"))
stopifnot(identical(saved$stale_periods, c(AT = "2026-12-17")))
stored <- read.csv(gzfile(file.path(output, "history", paste0("chart_period=", WEEK), "charts.csv.gz")))
markets <- read.csv(file.path(output, "history", paste0("chart_period=", WEEK), "markets.csv"))
stopifnot(!"AT" %in% stored$country_code, markets$status[markets$country_code == "AT"] == "failed",
          markets$row_count[markets$country_code == "AT"] == 0L)

for (failing in list(head(national, 11), "GLOBAL")) {
  fetch_kworb_country <- source_with(failing)
  blocked <- tempfile("blocked-")
  stopifnot(suppressMessages(fetch_validate_main(blocked, history)) == 1L,
            !file.exists(file.path(blocked, "chart-run.rds")), !dir.exists(file.path(blocked, "history")))
}
fetch_kworb_country <- real_fetch
Sys.unsetenv("GITHUB_OUTPUT")
cat("partial publication tests passed\n")
