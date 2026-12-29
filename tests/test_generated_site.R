library(rvest)
library(jsonlite)

site_dir <- Sys.getenv("MUSICCHARTS_SITE_DIR", unset = "_site")
validated_run_path <- trimws(Sys.getenv("MUSICCHARTS_VALIDATED_RUN"))
chart_run <- if (nzchar(validated_run_path)) readRDS(validated_run_path) else NULL

required_files <- c(
  "index.html",
  "world-music-watch.css",
  "CNAME",
  "robots.txt",
  "sitemap.xml",
  "deployment-manifest.json"
)
stopifnot(all(file.exists(file.path(site_dir, required_files))))

page <- read_html(file.path(site_dir, "index.html"))
one <- function(selector, attribute = NULL) {
  nodes <- html_elements(page, selector)
  stopifnot(length(nodes) == 1L)
  if (is.null(attribute)) html_text2(nodes) else html_attr(nodes, attribute)
}

stopifnot(grepl("MusicCharts.world", one("title"), fixed = TRUE))
stopifnot(nzchar(one('meta[name="description"]', "content")))
stopifnot(identical(one('link[rel="canonical"]', "href"), "https://musiccharts.world/"))
stopifnot(nzchar(one('meta[property="og:title"]', "content")))
stopifnot(nzchar(one('meta[property="og:description"]', "content")))
stopifnot(nzchar(one('meta[name="twitter:card"]', "content")))
stopifnot(length(html_elements(page, "h1")) == 1L)
stopifnot(length(html_elements(page, 'meta[http-equiv="refresh"]')) == 0L)

visible_page <- read_html(file.path(site_dir, "index.html"))
xml2::xml_remove(html_elements(visible_page, "script, style"))
body_text <- html_text2(html_element(visible_page, "body"))
stopifnot(grepl("Chart week ending", body_text, fixed = TRUE))
stopifnot(grepl("not affiliated with or endorsed by Spotify", body_text, fixed = TRUE))
stopifnot(grepl("Method.", body_text, fixed = TRUE))
stopifnot(grepl("Source and positioning.", body_text, fixed = TRUE))
stopifnot(grepl("Publication metadata.", body_text, fixed = TRUE))
stopifnot(grepl("Chart period:", body_text, fixed = TRUE))
stopifnot(grepl("Data fetched at:", body_text, fixed = TRUE))
stopifnot(grepl("Site deployed at:", body_text, fixed = TRUE))
stopifnot(grepl("Git commit:", body_text, fixed = TRUE))
stopifnot(grepl("GitHub Actions run:", body_text, fixed = TRUE))
stopifnot(!grepl("MUSICCHARTS_TEST_MARKETS", body_text, fixed = TRUE))

assert_no_match <- function(values, pattern, label) {
  values <- values[!is.na(values) & nzchar(values)]
  matches <- unique(values[grepl(pattern, values, perl = TRUE)])
  if (length(matches) > 0L) {
    fragments <- unique(unlist(regmatches(
      matches,
      gregexpr(pattern, matches, perl = TRUE)
    )))
    stop(label, ": ", paste(head(fragments, 10L), collapse = " | "), call. = FALSE)
  }
}

# Loopback hosts are forbidden only where a value represents a production URL.
# Quarto's own inline localhostRegex implementation is code, not a published URL.
loopback_pattern <- "(?i)(?:localhost|127\\.0\\.0\\.1|0\\.0\\.0\\.0|\\[::1\\])"
stopifnot(
  grepl(loopback_pattern, "http://localhost:8000/preview", perl = TRUE),
  grepl(loopback_pattern, "http://127.0.0.1/site", perl = TRUE),
  !grepl(loopback_pattern, "https://musiccharts.world/", perl = TRUE)
)
published_urls <- c(
  html_attr(html_elements(page, "a[href], link[href]"), "href"),
  html_attr(html_elements(page, "script[src], iframe[src], img[src], source[src]"), "src"),
  html_attr(html_elements(page, "form[action]"), "action"),
  html_attr(html_elements(page, "video[poster]"), "poster"),
  html_attr(html_elements(page, "object[data]"), "data"),
  html_attr(html_elements(page, 'meta[property="og:url"], meta[name="twitter:url"], meta[itemprop="url"]'), "content")
)
assert_no_match(published_urls, loopback_pattern, "Loopback host leaked into a published URL")

# Placeholder checks target static/template material and explicit markers. Chart
# panels and data cards are removed so ordinary international titles containing
# words such as "Todo" remain valid content.
placeholder_pattern <- paste(c(
  "(?i)\\bTODO\\s*:",
  "(?i)\\bFIXME\\s*:",
  "(?i)\\bXXX\\s*:",
  "(?i)\\bTBD\\b",
  "(?i)LOREM\\s+IPSUM",
  "(?i)EXAMPLE\\.COM",
  "(?i)YOUR_[A-Z0-9_]+_HERE",
  "(?i)REPLACE[_ -]ME",
  "(?i)__PLACEHOLDER__",
  "\\{\\{[^{}]+\\}\\}",
  "<%=?[^%]+%>",
  "(?i)\\[(?:TODO|FIXME|TBD|PLACEHOLDER)\\]"
), collapse = "|")
stopifnot(
  grepl(placeholder_pattern, "TODO: replace this block", perl = TRUE),
  grepl(placeholder_pattern, "FIXME: temporary copy", perl = TRUE),
  !grepl(placeholder_pattern, "Todo Lo Fue", perl = TRUE),
  !grepl(placeholder_pattern, "Peão Todo Tatuado", perl = TRUE)
)

static_page <- read_html(file.path(site_dir, "index.html"))
xml2::xml_remove(html_elements(static_page, "script, style, .country-panel, .outlier"))
static_text <- html_text2(html_element(static_page, "body"))
static_attributes <- unname(unlist(lapply(html_elements(static_page, "*"), xml2::xml_attrs)))
html_comments <- xml2::xml_text(xml2::xml_find_all(page, "//comment()"))
template_files <- c("world-music-watch.qmd", "world-music-watch.css")
template_files <- template_files[file.exists(template_files)]
template_source <- unlist(lapply(template_files, readLines, warn = FALSE), use.names = FALSE)
assert_no_match(
  c(static_text, static_attributes, html_comments, template_source),
  placeholder_pattern,
  "Development placeholder leaked into generated output"
)

if (!is.null(chart_run)) {
  source("R/fetch_charts.R")
  stopifnot(chart_run$validation_status %in% c("pass", "partial"))
  stale_periods <- chart_run$stale_periods
  configured_count <- length(chart_run$configured_markets)
  successful_count <- length(chart_run$successful_markets)
  unavailable_count <- length(chart_run$unavailable_markets)
  expected_period <- format(as.Date(chart_run$chart_period), "%d %B %Y")

  expected_market_count <- suppressWarnings(as.integer(Sys.getenv("MUSICCHARTS_EXPECTED_MARKETS")))
  if (is.na(expected_market_count)) expected_market_count <- length(WORLD_MUSIC_WATCH_COUNTRIES)
  stopifnot(configured_count == expected_market_count)
  expected_display_period <- paste(
    format(as.Date(chart_run$chart_period), "%B"),
    as.integer(format(as.Date(chart_run$chart_period), "%d")),
    format(as.Date(chart_run$chart_period), "%Y")
  )
  stopifnot(grepl(paste0("Chart week ending ", expected_display_period), body_text, fixed = TRUE))
  stopifnot(length(chart_run$affected_markets) < PUBLICATION_POLICY$block_publication_from_failed_markets,
            identical(chart_run$validation_status == "partial", length(chart_run$affected_markets) > 0L))
  stopifnot(grepl(
    sprintf("Coverage for this issue: %d of %d configured markets loaded; %d unavailable",
            successful_count, configured_count, unavailable_count),
    body_text,
    fixed = TRUE
  ))
  if (unavailable_count == 0L) {
    stopifnot(grepl("No configured markets were unavailable", body_text, fixed = TRUE))
  } else {
    stopifnot(grepl("Unavailable markets:", body_text, fixed = TRUE))
  }
} else {
  configured_count <- as.integer(Sys.getenv("MUSICCHARTS_EXPECTED_MARKETS", unset = "3"))
  successful_count <- configured_count
  stale_periods <- character()
}
selectable_count <- successful_count + length(stale_periods)

track_buttons <- html_elements(page, "button.track-row")
stopifnot(length(track_buttons) == 50L)
stopifnot(all(html_attr(track_buttons, "type") == "button"))
stopifnot(all(nzchar(html_attr(track_buttons, "aria-label"))))
stopifnot(all(html_attr(track_buttons, "aria-pressed") %in% c("true", "false")))
stopifnot(length(html_elements(page, "li.track-row")) == 0L)
stopifnot(length(html_elements(page, "iframe:not([title])")) == 0L)

queue_json <- html_text(html_element(page, "#track-queues-data"))
stopifnot(nzchar(queue_json))
track_queues <- fromJSON(queue_json, simplifyVector = FALSE)
stopifnot(length(track_queues) == selectable_count + 1L)
stopifnot(all(vapply(track_queues, length, integer(1)) == 50L))
stopifnot(all(vapply(
  unlist(track_queues, recursive = FALSE),
  function(track) all(c("trackId", "title", "artist", "rank", "change") %in% names(track)),
  logical(1)
)))

options <- html_elements(page, "#country-select option")
enabled_options <- html_elements(page, "#country-select option:not([disabled])")
panels <- html_elements(page, ".country-panel")
stopifnot(length(options) == configured_count + 1L)
stopifnot(length(enabled_options) == selectable_count + 1L)
stopifnot(length(panels) == 1L)
if (!is.null(chart_run)) {
  stopifnot(setequal(html_attr(enabled_options, "value"), c("GLOBAL", chart_run$successful_markets, names(stale_periods))))
  stopifnot(setequal(names(track_queues), c("GLOBAL", chart_run$successful_markets, names(stale_periods))))

  # Failed markets never reach the analytical data, and a chart shown in their
  # place carries its own date in the dropdown, notices and source line.
  stopifnot(!any(chart_run$affected_markets %in% chart_run$charts$country_code))
  widgets <- lapply(html_text(html_elements(page, 'script[type="application/json"][data-for]')),
                    fromJSON, simplifyVector = FALSE)
  traces <- unlist(lapply(widgets, function(widget) widget$x$data), recursive = FALSE)
  for (trace in Filter(function(trace) isTRUE(trace$type %in% c("choropleth", "heatmap")), traces)) {
    stopifnot(length(if (trace$type == "heatmap") trace$x else trace$locations) == successful_count)
  }
  defaults <- fromJSON(html_text(html_element(page, "#country-defaults-data")), simplifyVector = FALSE)
  for (code in names(stale_periods)) {
    period <- as.Date(stale_periods[[code]])
    label <- paste0("week ending ", as.integer(format(period, "%d")), format(period, " %B %Y"))
    option <- html_text2(html_elements(page, sprintf('#country-select option[value="%s"]', code)))
    notices <- html_text2(html_elements(page, ".coverage-notice"))
    first <- chart_run$stale_charts[chart_run$stale_charts$country_code == code & chart_run$stale_charts$rank == 1L, ]
    stopifnot(grepl(paste("stale,", label), option, fixed = TRUE),
              length(notices) == 2L, all(grepl(label, notices, fixed = TRUE)),
              grepl(label, defaults[[code]]$staleHtml, fixed = TRUE),
              grepl(paste(stale_periods[[code]], "(stale)"), defaults[[code]]$sourceHtml, fixed = TRUE),
              identical(track_queues[[code]][[1]]$trackId, first$track_id))
  }
  stopifnot(all(vapply(defaults[setdiff(names(defaults), names(stale_periods))],
                       function(x) is.null(x$staleHtml), logical(1))))
  if ("IN" %in% chart_run$excluded_markets) {
    stopifnot(!"IN" %in% names(track_queues), !"IN" %in% chart_run$charts$country_code,
              nrow(chart_run$results$IN$data) == 0L,
              length(html_elements(page, '#country-select option[value="IN"][disabled]')) == 1L,
              all(grepl("India is unavailable", html_text2(html_elements(page, ".coverage-notice")), fixed = TRUE)),
              grepl("India is excluded from every comparison, calculation, and ranking", body_text, fixed = TRUE))
    maps <- Filter(function(trace) identical(trace$type, "choropleth"), traces)
    heatmaps <- Filter(function(trace) identical(trace$type, "heatmap"), traces)
    stopifnot(length(maps) == 1L, length(heatmaps) == 1L,
              !"IND" %in% unlist(maps[[1]]$locations),
              length(maps[[1]]$locations) == successful_count,
              !"India" %in% unlist(heatmaps[[1]]$x),
              length(heatmaps[[1]]$x) == successful_count)
  }
}
panel_button_counts <- vapply(
  panels,
  function(panel) length(html_elements(panel, "button.track-row")),
  integer(1)
)
stopifnot(all(panel_button_counts == 50L))

local_assets <- unique(c(
  html_attr(html_elements(page, 'link[rel="stylesheet"][href]'), "href"),
  html_attr(html_elements(page, "script[src]"), "src")
))
local_assets <- local_assets[!is.na(local_assets) & !grepl("^(https?:)?//|^data:", local_assets)]
local_assets <- sub("[?#].*$", "", local_assets)
local_assets <- sub("^/", "", local_assets)
stopifnot(all(file.exists(file.path(site_dir, local_assets))))

robots <- paste(readLines(file.path(site_dir, "robots.txt"), warn = FALSE), collapse = "\n")
stopifnot(grepl("https://musiccharts.world/sitemap.xml", robots, fixed = TRUE))

manifest <- read_json(file.path(site_dir, "deployment-manifest.json"), simplifyVector = FALSE)
manifest_required <- c(
  "schema_version", "chart_period", "fetched_at", "source_url", "configured_markets",
  "successful_markets", "failed_markets", "unavailable_markets", "market_statuses",
  "worldwide_row_count", "site_bytes", "warning_count", "warnings", "validation", "commit", "workflow",
  "run_id", "run_attempt", "run_url", "rendered_at", "deployed_at"
)
stopifnot(all(manifest_required %in% names(manifest)))
stopifnot(manifest$validation$status %in% c("pass", "partial"))
if (!is.null(chart_run)) {
  stopifnot(identical(manifest$validation$status, chart_run$validation_status),
            setequal(vapply(manifest$market_failures, `[[`, character(1), "code"), chart_run$affected_markets))
}
stopifnot(!any(c("charts", "tracks", "chart_rows") %in% names(manifest)))
assert_no_match(
  jsonlite::toJSON(manifest, auto_unbox = TRUE, null = "null"),
  loopback_pattern,
  "Loopback host leaked into deployment metadata"
)

cat("generated-site tests passed\n")
