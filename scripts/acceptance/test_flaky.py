"""The flaky-test detector (flaky.py) over a limiter state folder made here: a test is listed only when it both passed
and failed on one commit, in the lead's folders unless every folder is asked for."""

import json
import tempfile
import unittest
from pathlib import Path

import flaky

PASS = "\U00100000  Test sendsOnce() passed after 0.120 seconds.\n"
FAIL = ("\U00100000  Test sendsOnce() recorded an issue at SendTests.swift:12:5: Expectation failed\n"
        "\U00100000  Test sendsOnce() failed after 0.300 seconds with 1 issue.\n")
OTHER = "\U00100000  Test other(route:) passed after 0.010 seconds.\n"


class FlakyTests(unittest.TestCase):
    def setUp(self) -> None:
        self.folder = tempfile.TemporaryDirectory()
        self.state = Path(self.folder.name)
        (self.state / "jobs" / "done").mkdir(parents=True)
        (self.state / "logs").mkdir()

    def tearDown(self) -> None:
        self.folder.cleanup()

    def job(self, ident: str, label: str, cwd: str, output: str, kind: str = "test") -> None:
        log = self.state / "logs" / f"{ident}.log"
        log.write_text(output)
        record = {"id": ident, "class": kind, "label": label, "cwd": cwd, "started": 1.0, "log": str(log)}
        (self.state / "jobs" / "done" / f"{ident}.json").write_text(json.dumps(record))

    def test_a_pass_and_a_fail_on_one_commit_in_the_leads_folder_is_listed_with_its_file(self) -> None:
        self.job("1115-100000-aaaa", "merge check abcdef123: unit", "/x/lead-check", PASS + OTHER)
        self.job("1115-110000-bbbb", "merge check abcdef123: unit", "/x/lead-check", FAIL + OTHER)

        listed = flaky.flakes(flaky.survey(self.state, "1115"))

        self.assertEqual([(f.test, f.file, f.commit, f.passed, f.failed, f.lead) for f in listed],
                         [("sendsOnce()", "SendTests", "abcdef123", ["1115-100000-aaaa"], ["1115-110000-bbbb"], True)])

    def test_a_pass_and_a_fail_on_different_commits_is_not_listed(self) -> None:
        self.job("1115-100000-aaaa", "merge check abcdef123: unit", "/x/lead-check", PASS)
        self.job("1115-110000-bbbb", "merge check 123abcdef: unit", "/x/lead-check", FAIL)

        self.assertEqual(flaky.flakes(flaky.survey(self.state, "1115")), [])

    def test_a_helpers_folder_counts_only_when_every_folder_is_asked_for(self) -> None:
        self.job("1115-100000-aaaa", "helper run abcdef123", "/x/t3-1234", PASS)
        self.job("1115-110000-bbbb", "helper run abcdef123", "/x/t3-1234", FAIL)
        found = flaky.survey(self.state, "1115")

        self.assertEqual(flaky.flakes(found), [])
        self.assertEqual([(f.test, f.lead) for f in flaky.flakes(found, all_folders=True)], [("sendsOnce()", False)])

    def test_jobs_before_since_and_jobs_that_ran_no_tests_are_left_out(self) -> None:
        self.job("1114-100000-aaaa", "merge check abcdef123: unit", "/x/lead-check", PASS)
        self.job("1115-110000-bbbb", "merge check abcdef123: unit", "/x/lead-check", FAIL)
        self.job("1115-120000-cccc", "merge check abcdef123: lint", "/x/lead-check", PASS, kind="lint")

        found = flaky.survey(self.state, "1115")

        self.assertEqual([j.id for j in found], ["1115-110000-bbbb"])
        self.assertEqual(flaky.flakes(found), [])

    def test_the_exit_status_says_whether_a_test_both_passed_and_failed(self) -> None:
        self.job("1115-100000-aaaa", "merge check abcdef123: unit", "/x/lead-check", PASS)
        self.assertEqual(flaky.main(["--state", str(self.state), "--since", "1115"]), 0)
        self.job("1115-110000-bbbb", "merge check abcdef123: unit", "/x/lead-check", FAIL)
        self.assertEqual(flaky.main(["--state", str(self.state), "--since", "1115"]), 1)


if __name__ == "__main__":
    unittest.main()
