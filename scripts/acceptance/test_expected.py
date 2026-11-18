"""The table's expected results and a run's surprises (`expected.py`, `expected.txt`): the file names every row the
runner has, with a result it knows; a run prints only the rows whose result differs, a pass where a failure is expected
included.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_expected.py
"""

from __future__ import annotations

import re
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import expected  # noqa: E402


def declared() -> set:
    ids = set()
    for path in HERE.glob("rows_*.py"):
        ids.update(re.findall(r'@(?:kit\.)?row\("([A-Z][0-9A-Z]*)"', path.read_text()))
    return ids


class FileTests(unittest.TestCase):
    def test_the_file_names_every_row_the_runner_has_with_a_known_result(self) -> None:
        named = expected.load()
        self.assertEqual(sorted(declared() - set(named)), [], "rows the expected results do not name")
        # A row written on a branch of its own may be named before it lands, saying so ("on branch …").
        stray = [row for row in set(named) - declared() if named[row][1] != "pending registration"]
        self.assertEqual(sorted(stray), [], "names in the expected results that are no row and name no branch")

    def test_an_unknown_result_is_refused(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "expected.txt"
            path.write_text("A1 PASSES typo\n")
            with self.assertRaises(ValueError):
                expected.load(path)


    def test_a_row_named_twice_is_refused(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "expected.txt"
            path.write_text("A1 PASS one branch's reading\nB2 PASS\nA1 FAILS-FOR-THE-APP another branch's reading\n")
            with self.assertRaises(ValueError):
                expected.load(path)


class SurpriseTests(unittest.TestCase):
    def setUp(self) -> None:
        self.folder = tempfile.TemporaryDirectory()
        self.path = Path(self.folder.name) / "expected.txt"
        self.path.write_text("# a comment\nA1 PASS passed today\nB19 FAILS-FOR-THE-APP the status does not save\n"
                             "E2 NOT-RUN needs the permission\n")

    def tearDown(self) -> None:
        self.folder.cleanup()

    def test_results_as_expected_are_no_surprise(self) -> None:
        self.assertEqual(expected.surprises({"A1": "pass", "B19": "fail", "E2": "skipped: no permission"}, self.path), [])

    def test_a_pass_where_a_failure_is_expected_is_a_surprise(self) -> None:
        found = expected.surprises({"B19": "pass"}, self.path)
        self.assertEqual(len(found), 1)
        self.assertIn("B19: expected FAILS-FOR-THE-APP", found[0])

    def test_a_failure_a_run_of_a_not_run_row_and_an_unnamed_row_are_surprises(self) -> None:
        found = expected.surprises({"A1": "fail", "E2": "pass", "Z9": "pass"}, self.path)
        self.assertEqual([line.split(":")[0] for line in found], ["A1", "E2", "Z9"])


if __name__ == "__main__":
    unittest.main()
