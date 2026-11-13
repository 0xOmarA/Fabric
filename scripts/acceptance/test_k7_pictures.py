"""Row K7 takes a picture of a window only in a run started with `--pictures` (`screencapture -l`).

macOS asked the person at the Mac to confirm Screen Recording for the capturing process at 03:21 on 2026-11-13 although
`axdrive capturable` read yes, so no ordinary, rerun or recorded run may reach `screencapture`: without the option K7
does not even ask whether capture is allowed, its capture function refuses, no other function of the row names
`screencapture`, and the runner refuses `--pictures` together with `--record`.

`kit.run` is replaced by a recorder that answers "yes" to `axdrive capturable`, so a check that let the call through
would reach `screencapture` here; nothing is captured and no window is read.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_k7_pictures.py
"""

from __future__ import annotations

import ast
import subprocess
import sys
import unittest
from pathlib import Path
from typing import Any, List
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402
import rows_k7  # noqa: E402
import run  # noqa: E402

HERE = Path(__file__).resolve().parent


class Recorder:
    """`kit.run` that records each command and answers yes to `axdrive capturable`."""

    def __init__(self) -> None:
        self.commands: List[List[str]] = []

    def __call__(self, command: List[str], **_: Any) -> subprocess.CompletedProcess:
        self.commands.append([str(part) for part in command])
        answer = "yes\n" if command[-1] == "capturable" else ""
        return subprocess.CompletedProcess(command, 0, answer, "")

    def captured(self) -> bool:
        return any("screencapture" in part for command in self.commands for part in command)


class Row:
    """The row's state as K7 reads it: whether the run allows pictures, and its notes."""

    def __init__(self, pictures: bool) -> None:
        self.pictures = pictures
        self.notes: List[str] = []
        self.folder = Path("/private/tmp")

    def note(self, text: str) -> None:
        self.notes.append(text)

    def wait(self, what: str, predicate: Any, timeout: float, interval: float = 0.25) -> Any:
        return predicate()


class K7Pictures(unittest.TestCase):
    def setUp(self) -> None:
        self.recorder = Recorder()
        patch = mock.patch.object(kit, "run", self.recorder)
        patch.start()
        self.addCleanup(patch.stop)

    def test_without_the_option_no_picture_is_wanted_and_capture_is_not_even_asked(self) -> None:
        # Arrange
        t = Row(pictures=False)

        # Act
        wanted = rows_k7.pictures_wanted(t)  # type: ignore[arg-type]

        # Assert
        self.assertFalse(wanted)
        self.assertEqual(self.recorder.commands, [])
        self.assertTrue(any(note.startswith("picture part not run: needs --pictures") for note in t.notes), t.notes)

    def test_the_capture_function_refuses_without_the_option_and_never_reaches_screencapture(self) -> None:
        # Arrange
        t = Row(pictures=False)
        look = mock.Mock(mode="light", window=(0, 0, 100, 100))

        # Act
        with self.assertRaises(kit.SetupError):
            rows_k7.capture(t, mock.Mock(pid=1), look)  # type: ignore[arg-type]

        # Assert
        self.assertFalse(self.recorder.captured(), self.recorder.commands)

    def test_with_the_option_the_grant_is_asked_once_and_nothing_is_captured_yet(self) -> None:
        # Arrange
        t = Row(pictures=True)

        # Act
        wanted = rows_k7.pictures_wanted(t)  # type: ignore[arg-type]

        # Assert
        self.assertTrue(wanted)
        self.assertEqual([command[-1] for command in self.recorder.commands], ["capturable"])
        self.assertFalse(self.recorder.captured())

    def test_no_function_of_the_row_but_capture_names_screencapture(self) -> None:
        # Arrange
        tree = ast.parse((HERE / "rows_k7.py").read_text())

        # Act
        naming = sorted(node.name for node in tree.body if isinstance(node, ast.FunctionDef)
                        and any(isinstance(inner, ast.Constant) and isinstance(inner.value, str)
                                and "screencapture" in inner.value and "/" in inner.value
                                for inner in ast.walk(node)))

        # Assert
        self.assertEqual(naming, ["capture"])

    def test_the_runner_refuses_pictures_with_record(self) -> None:
        # Act
        with mock.patch.object(sys, "stderr"):
            status = run.main(["--pictures", "--record", "--only", "K7"])

        # Assert
        self.assertEqual(status, 2)
        self.assertEqual(self.recorder.commands, [])


if __name__ == "__main__":
    unittest.main()
