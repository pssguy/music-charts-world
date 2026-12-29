#!/usr/bin/env python3

import json
import os
import sys
from datetime import date, datetime, timezone


def value(name: str, fallback: str = "not available") -> str:
    return os.environ.get(name, "").strip() or fallback


def period_label(raw: str) -> str:
    try:
        period = date.fromisoformat(raw)
    except ValueError:
        return raw
    return f"Chart week ending {period.strftime('%B')} {period.day}, {period.year} ({raw})"


def annotate(level: str, message: str) -> None:
    """Show a message on the GitHub run page."""
    escaped = message.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    print(f"::{level}::{escaped}")


def table_cell(raw: object) -> str:
    return str(raw).replace("|", "&#124;").replace("\r", " ").replace("\n", " ")


try:
    market_failures = json.loads(value("MARKET_FAILURES", "[]"))
except ValueError:
    market_failures = []
failure_level = value("FAILURE_LEVEL", "unknown")
deployed = value("DEPLOY_RESULT", "not run") == "success"


def shown_instead(item: dict) -> str:
    period = item.get("shown_chart_period")
    if not deployed:
        return "nothing was deployed by this run, so the live site is unchanged" + (
            f" (previous accepted chart: week ending {period})" if period else "")
    if period:
        return f"the site shows its previous accepted chart, week ending {period}, marked stale"
    return "no previous accepted chart exists, so the site shows it as unavailable"


stages = {
    "Prepare": value("PREPARE_RESULT", "not run"),
    "Fetch, validate, and publication gate": value("FETCH_RESULT", "not run"),
    "Primary render job": value("PRIMARY_RENDER_RESULT", "not run"),
    "Fallback render job": value("FALLBACK_RENDER_RESULT", "not run"),
    "Render candidate gate": value("RENDER_CANDIDATE_RESULT", "not run"),
    "Test": value("TEST_RESULT", "not run"),
    "Deploy": value("DEPLOY_RESULT", "not run"),
}
candidate_renderer = value("CANDIDATE_RENDERER")
failed = [
    name
    for name, result in stages.items()
    if result in {"failure", "cancelled", "timed_out"}
    and not (name == "Primary render job" and candidate_renderer == "fallback")
]
publication_status = value("PUBLICATION_STATUS")
release_action = value("RELEASE_ACTION")
if publication_status == "not available" and stages["Fetch, validate, and publication gate"] != "success":
    publication_status = "validation-blocked"
    release_action = "fail"

if publication_status == "no-new-period":
    outcome = "No new chart period; deployment correctly skipped"
elif publication_status == "publication-deferred":
    outcome = "Publication deferred; Friday source has not published the expected period"
elif publication_status == "stale-source":
    outcome = "Stale source blocked publication"
elif publication_status == "older-than-live":
    outcome = "Older-than-live chart blocked publication"
elif publication_status == "unexpected-source-period":
    outcome = "Unexpected source period blocked publication"
elif stages["Deploy"] == "success" and market_failures:
    outcome = f"Deployment completed with {len(market_failures)} failed market(s)"
elif stages["Deploy"] == "success":
    if candidate_renderer == "fallback":
        outcome = "Deployment completed after fresh-runner render recovery"
    else:
        outcome = "Deployment completed"
elif stages["Render candidate gate"] == "failure":
    outcome = "No unique successful render candidate; deployment blocked"
elif failed:
    outcome = f"Stopped at {failed[0]}"
else:
    outcome = "Deployment did not run"

lines = [
    "# MusicCharts.world weekly publication",
    "",
    f"**Outcome:** {outcome}",
    "",
    "## Publication decision",
    "",
    f"- Status: {publication_status}",
    f"- Release action: {release_action}",
    f"- Fetched chart period: {period_label(value('CHART_PERIOD'))}",
    f"- Expected chart period: {value('EXPECTED_PERIOD')} (America/Vancouver calendar)",
    f"- Previously live chart period: {value('LIVE_PERIOD')}",
    f"- Source URL: {value('SOURCE_URL')}",
    f"- Live-manifest warning: {value('MANIFEST_WARNING', 'none')}",
    "",
    "## Source validation",
    "",
    f"- Coverage policy: {value('COVERAGE_POLICY')}",
    f"- Market failure level: {failure_level}",
    "- Per-market periods, source URLs, attempts and errors: see the Fetch job summary and validation-report artifact (retained 30 days).",
    f"- Data fetched at: {value('FETCHED_AT')}",
    f"- Configured markets: {value('CONFIGURED_COUNT')}",
    f"- Configured market names: {value('CONFIGURED_NAMES')}",
    f"- Successful markets: {value('SUCCESSFUL_COUNT')} - {value('SUCCESSFUL_NAMES', 'none')}",
    f"- Failed markets: {value('FAILED_COUNT')} - {value('FAILED_NAMES', 'none')}",
    f"- Unavailable markets: {value('UNAVAILABLE_COUNT')} - {value('UNAVAILABLE_NAMES', 'none')}",
    f"- Worldwide rows: {value('WORLDWIDE_ROW_COUNT')}",
    f"- Warnings: {value('WARNING_COUNT')}",
    f"- Warning details: {value('WARNING_MESSAGES', 'none')}",
    f"- Critical failures: {value('CRITICAL_FAILURE_COUNT')}",
    f"- Failed validation rules: {value('CRITICAL_FAILURES', 'none')}",
    f"- Structural validation: {value('VALIDATION_STATUS')}",
    "",
    *([
        "## Failed markets",
        "",
        "| Market | Failure | Result on the site |",
        "|---|---|---|",
        *[f"| {item['code']} | {table_cell(item['failure_type'])}: {table_cell('; '.join(item['errors']))} "
          f"| {table_cell(shown_instead(item))} |" for item in market_failures],
        "",
    ] if market_failures else []),
    "## Gates",
    "",
    "| Stage | Result |",
    "|---|---|",
    *[f"| {name} | {result} |" for name, result in stages.items()],
    "",
    "## Rendered output",
    "",
    f"- Successful candidate source: {candidate_renderer}",
    f"- Primary candidate ready: {value('PRIMARY_CANDIDATE_READY', 'false')}",
    f"- Fallback candidate ready: {value('FALLBACK_CANDIDATE_READY', 'false')}",
    f"- Site bytes: {value('SITE_BYTES')}",
    f"- index.html bytes: {value('INDEX_BYTES')}",
    f"- Files: {value('FILE_COUNT')}",
    f"- Render-size warnings: {value('RENDER_WARNING_COUNT')}",
    f"- Git commit: {value('DEPLOYED_COMMIT')}",
    f"- GitHub Actions run: {value('RUN_URL')}",
]

if stages["Deploy"] == "success":
    lines += [
        "",
        "## Publication",
        "",
        f"- Page URL: {value('PAGE_URL')}",
        f"- Site deployed at: {datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}",
    ]
elif publication_status == "no-new-period":
    lines += [
        "",
        "The fetched chart period already matches the live manifest. The tested live site remains unchanged.",
    ]
elif publication_status == "publication-deferred":
    lines += [
        "",
        "Publication is explicitly deferred because the scheduled Friday source has not yet published the expected Thursday period.",
        "The fetched data passed structural validation, no deployment ran, and the live site remains unchanged.",
    ]
else:
    next_action = {
        "stale-source": "Wait for the source to publish the expected chart period, then start a fresh workflow run.",
        "older-than-live": "Investigate the source and live manifest before any further publication attempt.",
    }.get(
        publication_status,
        "Review the first incomplete gate and rerun only after it is resolved.",
    )
    lines += [
        "",
        "The Pages deployment gate was not completed, so the previously published site remains unchanged.",
        "",
        f"**Recommended next action:** {next_action}",
    ]

summary = "\n".join(lines) + "\n"
summary_path = os.environ.get("GITHUB_STEP_SUMMARY", "").strip()
if summary_path:
    with open(summary_path, "a", encoding="utf-8") as handle:
        handle.write(summary)
else:
    print(summary, end="")

if failure_level == "warn":
    for item in market_failures:
        annotate("warning", f"{item['code']} failed validation ({'; '.join(item['errors'])}); {shown_instead(item)}.")
elif failure_level in {"red", "block"} and market_failures:
    details = "; ".join(f"{item['code']}: {shown_instead(item)}" for item in market_failures)
    annotate("error", f"{len(market_failures)} source(s) failed validation. {details}.")

# Runs after deployment, so the passing markets are already published. A blocked
# run is already red because the fetch job failed.
if failure_level == "red":
    sys.exit(1)
