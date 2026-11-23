"""A runner inside a row-class job of the machine limiter takes that job as its row place and submits no second one;
inside any other job, or outside the limiter, it takes a place of its own.

Run: /usr/bin/python3 -B -m unittest test_row_place_enclosing (in scripts/acceptance)
"""

from __future__ import annotations

import subprocess
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

JOB = "1123-093238-14d8"


def answered(line: str):
    return lambda *args, **kwargs: subprocess.CompletedProcess(args, 0, stdout=line, stderr="")


class EnclosingRowJobTests(unittest.TestCase):
    def test_a_running_row_job_is_the_place(self) -> None:
        # Arrange
        line = f"{JOB} running 40s [row] OWNER components details real-window A1 log=/x.log\n"
        # Act
        with mock.patch.dict("os.environ", {"TESTQ_JOB": JOB}), mock.patch.object(kit, "run", answered(line)):
            found = kit.RowPlace.enclosing_row_job(["q"])
        # Assert
        self.assertEqual(found, JOB)

    def test_a_test_job_is_not(self) -> None:
        # Arrange
        line = f"{JOB} running 40s [test] OWNER something log=/x.log\n"
        # Act
        with mock.patch.dict("os.environ", {"TESTQ_JOB": JOB}), mock.patch.object(kit, "run", answered(line)):
            found = kit.RowPlace.enclosing_row_job(["q"])
        # Assert
        self.assertIsNone(found)

    def test_outside_the_limiter_there_is_none(self) -> None:
        # Arrange
        environment = {k: v for k, v in __import__("os").environ.items() if k != "TESTQ_JOB"}
        # Act
        with mock.patch.dict("os.environ", environment, clear=True), mock.patch.object(kit, "run") as called:
            found = kit.RowPlace.enclosing_row_job(["q"])
        # Assert
        self.assertIsNone(found)
        called.assert_not_called()


if __name__ == "__main__":
    unittest.main()
