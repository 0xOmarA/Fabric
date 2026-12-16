"""Replay Swift Testing's actual event streams through the same judge for every runner."""
import json
import runpy
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace


ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "Tests/FabricToolingTests/Fixtures/events"
REPORT = runpy.run_path(str(ROOT / "scripts/test-report.py"))
ALPHA = "RecorderAlphaTests.OutcomeTests/"


class TestReport(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.xml = self.root / "events.xml"

    def judge(self, fixture="parallel", *, extra="", allowed="", status=0, mode="run"):
        stream = self.root / "events.jsonl"
        if fixture:
            extra = (FIXTURES / f"recorded-{fixture}.jsonl").read_text() + "\n" + extra
        stream.write_text(extra)
        manifest = self.root / "manifest"
        manifest.write_text(f"unit\t{status}\t{stream}\t5\t{self.xml}\n")
        skips = self.root / "skips"
        skips.write_text(allowed)
        report = REPORT["Report"](SimpleNamespace(
            manifest=manifest, expected_skips=skips, mode=mode, run_seconds=None, lint_seconds=None))
        report.judge()
        return report

    def test_actual_bundles_and_cases(self):
        for fixture in ("stable", "parallel"):
            with self.subTest(fixture=fixture):
                report = self.judge(fixture, allowed=ALPHA + "skipped()\tneeds an owner\n")
                outcomes = {test["id"]: test["outcome"] for test in report.tests}
                self.assertEqual(outcomes, {
                    ALPHA + "cases(value:)": "failed", ALPHA + "fails()": "failed",
                    ALPHA + "skipped()": "not run", ALPHA + "knownIssue()": "passed", ALPHA + "crashes()": "passed",
                    "RecorderAlphaTests.OtherSuiteTests/same()": "passed",
                    "RecorderAlphaTests.SharedNameTests/same()": "passed",
                    "RecorderBetaTests.SharedNameTests/same()": "passed",
                })
                self.assertIn("needs an owner", report.markdown())
                self.assertFalse(any(problem.startswith("NOT RUN") for problem in report.failures))
        test = next(item for item in report.tests if item["id"] == ALPHA + "cases(value:)")
        self.assertEqual([(case["case"], case["outcome"]) for case in test["cases"]],
                         [("1", "passed"), ("2", "failed"), ("3", "passed")])
        self.assertTrue(all(case["seconds"] is not None for case in test["cases"]))

    def test_skips_require_a_unique_reason(self):
        self.assertIn("NOT RUN " + ALPHA + "skipped()", self.judge().markdown())
        for invalid in ("A/a()\n", "A/a()\tone\nA/a()\ttwo\n"):
            with self.assertRaises(REPORT["InputError"]):
                self.judge(allowed=invalid)

    def test_failure_evidence_outside_a_function(self):
        self.assertFalse(self.judge("no-match").failures)
        self.assertTrue(self.judge("no-match", status=1).failures)
        self.assertTrue(self.judge("no-match", extra='{"kind":"event"').failures)
        for test in [None, "A.Suite"]:
            issue = {"kind": "event", "payload": {"kind": "issueRecorded", "testID": test, "issue": {"isFailure": True}}}
            self.assertIn("issue outside any test", self.judge("no-match", extra=json.dumps(issue)).markdown())
        self.xml.write_text("<testsuite><testcase><failure/></testcase></testsuite>")
        self.assertIn("xUnit report names 1 failed", self.judge("no-match").markdown())

    def test_unfinished_cases_survive_a_test_end(self):
        test = "T.Example/test(_:)/F.swift:1:1"
        records = [{"kind": "test", "payload": {"kind": "function", "id": test}}]
        for name in ("testStarted", "testCaseStarted", "testCaseEnded", "testEnded"):
            records.append({"kind": "event", "payload": {
                "kind": name, "testID": test, "_testCase": {"id": "a" if name.endswith("Started") else "b"}}})
        extra = "\n".join(map(json.dumps, records))
        self.assertIn("UNFINISHED T.Example/test(_:)", self.judge("no-match", extra=extra).markdown())

    def test_discovered_but_never_started(self):
        event = {"kind": "test", "payload": {"kind": "function", "id": "T.Example/test()/F.swift:1:1"}}
        self.assertIn("UNFINISHED T.Example/test()", self.judge("no-match", extra=json.dumps(event)).markdown())
