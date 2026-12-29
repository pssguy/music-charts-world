# Shared by the final report and per-market checkpoints. No chart rows in JSON.
chart_validation_report <- function(run) {
  json_array <- function(value) unname(as.list(value))
  shown_period <- function(code) {
    if (code %in% names(run$stale_periods)) run$stale_periods[[code]] else NULL
  }
  market_status <- function(result) {
    list(code = result$country_code, status = result$status,
         failure_type = result$failure_type, source_url = result$source_url,
         chart_period = as.character(result$chart_period),
         required_period = as.character(run$chart_period),
         shown_chart_period = shown_period(result$country_code),
         fetched_at = result$fetched_at, attempts = result$attempts,
         attempt_history = result$attempt_history, row_count = nrow(result$data),
         observed_row_count = result$observed_row_count,
         parser_failure_rate = result$parser_failure_rate,
         warnings = json_array(result$warnings), errors = json_array(result$errors))
  }
  list(
    schema_version = "2.0", complete = run$complete,
    coverage_policy = run$coverage_policy,
    chart_period = as.character(run$chart_period), fetched_at = run$fetched_at,
    source_url = run$source_url, coverage = as.list(run$coverage[1, , drop = TRUE]),
    configured_markets = json_array(run$configured_markets),
    successful_markets = json_array(run$successful_markets),
    failed_markets = json_array(run$failed_markets),
    unavailable_markets = json_array(run$unavailable_markets),
    excluded_markets = json_array(run$excluded_markets),
    failure_level = run$failure_level,
    market_failures = market_failures(run),
    worldwide_row_count = run$worldwide_row_count,
    warnings = json_array(run$warnings), critical_failures = json_array(run$critical_failures),
    validation = list(status = run$validation_status,
                      warning_count = length(run$warnings),
                      critical_failure_count = length(run$critical_failures)),
    worldwide_status = market_status(run$global_result),
    market_statuses = unname(lapply(run$results, market_status))
  )
}

# One record per failed source, used unchanged by the job summary, annotations,
# publication decision and public manifest. A NULL shown_chart_period means that
# no earlier accepted chart was available.
market_failures <- function(run) {
  results <- run$results[run$affected_markets]
  if (!identical(run$global_result$status, "success")) results <- c(list(run$global_result), results)
  unname(lapply(results, function(result) {
    code <- result$country_code
    list(code = code,
         failure_type = if (is.null(result$failure_type)) result$status else result$failure_type,
         errors = unname(as.list(result$errors)), source_url = result$source_url,
         attempts = result$attempts, observed_period = as.character(result$chart_period),
         shown_chart_period = if (code %in% names(run$stale_periods)) run$stale_periods[[code]] else NULL)
  }))
}

write_validation_report <- function(run, output_dir) {
  path <- file.path(output_dir, "validation-report.json")
  jsonlite::write_json(chart_validation_report(run), paste0(path, ".tmp"),
                       auto_unbox = TRUE, pretty = TRUE, na = "null", null = "null")
  if (!file.rename(paste0(path, ".tmp"), path)) stop("Could not replace validation report.")
}
