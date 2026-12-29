import contextlib
import gzip
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import date
from pathlib import Path
from unittest.mock import patch

from scripts.merge_chart_history import merge
from scripts.publication_gate import main as gate_main
from scripts.validation_diagnostics import finalize, write_json

ERROR = 'Duplicate track IDs occur within the displayed chart: abc "Last Christmas" at ranks 1 and 43.'
AT = dict(code="AT", failure_type="data_integrity", errors=[ERROR], attempts=1,
          source_url="https://kworb.net/spotify/country/at_weekly.html",
          observed_period="2026-12-24", shown_chart_period="2026-12-17")


def report(current, failures=(), level="warn", status="partial"):
    return dict(complete=True, coverage_policy="policy", successful_markets=list(current),
                failure_level=level, market_failures=list(failures), worldwide_status={},
                market_statuses=[], validation=dict(status=status))


class GateTests(unittest.TestCase):
    def run_gate(self, current, live_markets, live_period="2026-12-24", failures=()):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()), patch.dict(
            os.environ, {"GITHUB_OUTPUT": "", "GITHUB_STEP_SUMMARY": ""}
        ), patch("scripts.publication_gate.read_live_period", return_value=(date.fromisoformat(live_period), None)
        ), patch("scripts.publication_gate.read_live_markets", return_value=live_markets):
            write_json(Path(tmp) / "validation-report.json", report(current, failures))
            output = Path(tmp) / "publication-decision.json"
            code = gate_main(["--chart-period", "2026-12-24", "--source-url", "https://example.test",
                              "--run-at", "2026-12-26T18:00:00Z", "--output", str(output)])
            return code, json.loads(output.read_text(encoding="utf-8"))

    def test_new_week_deploys_and_decision_names_the_failed_market(self):
        code, decision = self.run_gate(["US"], None, "2026-12-17", [AT])
        self.assertEqual((code, decision["release_action"]), (0, "deploy"))
        self.assertEqual(decision["failed_markets"], [AT])
        self.assertEqual((decision["validation_status"], decision["failure_level"]), ("partial", "warn"))

    def test_same_week_redeploys_only_when_markets_are_gained_and_none_lost(self):
        _, repaired = self.run_gate(["US", "AT"], {"US"})
        self.assertEqual((repaired["status"], repaired["release_action"]), ("repaired-markets", "deploy"))
        self.assertEqual(repaired["repaired_markets"], ["AT"])
        for current, live in ((["US"], {"US"}), (["US"], {"US", "AT"}), (["AT", "GB"], {"US"}), (["US"], None)):
            with self.subTest(current=current, live=live):
                _, decision = self.run_gate(current, live)
                self.assertEqual((decision["status"], decision["release_action"]), ("no-new-period", "skip"))


class DiagnosticsTests(unittest.TestCase):
    def run_finalize(self, value, fetch, gate):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
            summary = Path(tmp) / "summary.md"
            write_json(Path(tmp) / "validation-report.json", value)
            with patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary)}):
                finalize(Path(tmp), fetch, gate)
            decision = Path(tmp) / "publication-decision.json"
            return summary.read_text(encoding="utf-8"), (
                json.loads(decision.read_text(encoding="utf-8")) if decision.exists() else None)

    def test_summary_lists_the_failure_and_previous_chart(self):
        summary, _ = self.run_finalize(report(["US"], [AT]), "success", "success")
        self.assertIn("ranks 1 and 43", summary)
        self.assertIn("| 2026-12-17 |", summary)

    def test_blocked_decision_names_the_failures(self):
        _, decision = self.run_finalize(report([], [AT], "block", "fail"), "failure", "skipped")
        self.assertEqual((decision["status"], decision["release_action"]), ("validation-blocked", "fail"))
        self.assertEqual(decision["failed_markets"], [AT])

    def test_cli_accepts_partial_but_not_fail(self):
        for status, expected in (("partial", 0), ("pass", 0), ("fail", 1)):
            with self.subTest(status=status), tempfile.TemporaryDirectory() as tmp:
                write_json(Path(tmp) / "validation-report.json", report(["US"], [AT], status=status))
                result = subprocess.run(
                    [sys.executable, "scripts/validation_diagnostics.py", "finalize", "--directory", tmp,
                     "--fetch-outcome", "success", "--gate-outcome", "success"],
                    capture_output=True, env={**os.environ, "GITHUB_STEP_SUMMARY": ""})
                self.assertEqual(result.returncode, expected)


class FinalSummaryTests(unittest.TestCase):
    def run_summary(self, level, failures, deploy="success"):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "summary.md"
            result = subprocess.run(
                [sys.executable, "scripts/write_final_summary.py"], capture_output=True, encoding="utf-8",
                env={**os.environ, "GITHUB_STEP_SUMMARY": str(path), "FAILURE_LEVEL": level,
                     "MARKET_FAILURES": json.dumps(failures), "DEPLOY_RESULT": deploy,
                     "PYTHONIOENCODING": "utf-8"})
            return result.returncode, result.stdout, path.read_text(encoding="utf-8")

    def test_few_failures_stay_green_with_one_warning_per_market(self):
        ch = {**AT, "code": "CH", "shown_chart_period": None, "errors": ["100% bad\nline"]}
        code, stdout, summary = self.run_summary("warn", [AT, ch])
        warnings = [line for line in stdout.splitlines() if line.startswith("::warning::")]
        self.assertEqual((code, len(warnings)), (0, 2))
        self.assertIn("::warning::AT failed validation", warnings[0])
        self.assertIn("week ending 2026-12-17", warnings[0])
        self.assertIn("100%25 bad%0Aline", warnings[1])
        self.assertIn("no previous accepted chart", warnings[1])
        self.assertIn("## Failed markets", summary)

    def test_warning_does_not_claim_a_deployment_that_did_not_happen(self):
        _, stdout, _ = self.run_summary("warn", [AT], "skipped")
        self.assertIn("live site is unchanged", stdout)
        self.assertNotIn("the site shows", stdout)

    def test_more_failures_turn_the_run_red_after_writing_the_summary(self):
        code, stdout, summary = self.run_summary("red", [AT] * 4)
        self.assertEqual(code, 1)
        self.assertIn("::error::4 source(s) failed", stdout)
        self.assertIn("Deployment completed with 4 failed market(s)", summary)

    def test_clean_run_has_no_annotation(self):
        code, stdout, summary = self.run_summary("none", [])
        self.assertEqual((code, stdout), (0, ""))
        self.assertNotIn("## Failed markets", summary)


class HistoryMergeTests(unittest.TestCase):
    def week(self, root, charts, markets):
        folder = Path(root) / "chart_period=2026-12-24"
        folder.mkdir(parents=True)
        (folder / "charts.csv.gz").write_bytes(gzip.compress(('"country_code","title"\n' + charts).encode()))
        (folder / "markets.csv").write_bytes(('"country_code","status"\n' + markets).encode())
        return folder

    def test_adds_only_missing_passing_markets_and_keeps_stored_rows(self):
        with tempfile.TemporaryDirectory() as tmp:
            stored = self.week(f"{tmp}/a", '"US","Old ""x"",\nline"\n', '"AT","failed"\n"CH","failed"\n"US","success"\n')
            incoming = self.week(f"{tmp}/b", '"AT","New"\n"CH","Bad"\n"US","Changed"\n',
                                 '"AT","success"\n"CH","failed"\n"US","success"\n')
            self.assertEqual(merge(stored, incoming), ["AT"])
            self.assertEqual(gzip.decompress((stored / "charts.csv.gz").read_bytes()).decode(),
                             '"country_code","title"\n"US","Old ""x"",\nline"\n"AT","New"\n')
            self.assertEqual((stored / "markets.csv").read_text(),
                             '"country_code","status"\n"AT","success"\n"CH","failed"\n"US","success"\n')

    def test_nothing_to_add_leaves_the_files_untouched(self):
        with tempfile.TemporaryDirectory() as tmp:
            stored = self.week(f"{tmp}/a", '"US","Old"\n', '"US","success"\n')
            incoming = self.week(f"{tmp}/b", '"US","Changed"\n', '"US","success"\n')
            before = (stored / "charts.csv.gz").read_bytes()
            self.assertEqual(merge(stored, incoming), [])
            self.assertEqual((stored / "charts.csv.gz").read_bytes(), before)


if __name__ == "__main__":
    unittest.main()
