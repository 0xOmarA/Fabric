"""The runner's step for a menu a control builds when it is pressed (`App.in_app_built_menu`, row B21's Add menu): one
in-app `press-pick` with the control and the item, then `pressed-menu` read until the app says the item was performed
(status 0), with every read that says "no menu yet" (status 3) read again within the bound and any other answer, or the
bound, failing the step with the app's words. The step is noted as done in-app.

The copy is a stand-in: `App.ax` answers as the in-app driver does and records what it was asked.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_built_menu.py
"""

from __future__ import annotations

import json
import subprocess
import sys
import types
import unittest
from pathlib import Path
from typing import Any, List, Optional, Tuple
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import backends  # noqa: E402
import kit  # noqa: E402

PICKED = json.dumps({"control": "AXMenuButton “Add”", "item": "Add Email Address…",
                     "items": ["Add Email Address…", "Add Phone Number…"]})


class StandIn:
    """`App` with an in-app socket whose `pressed-menu` answers `answers` in turn (status, output, error)."""

    def __init__(self, answers: List[Tuple[int, str, str]]):
        self.answers = answers
        self.asked: List[Tuple[Tuple[str, ...], Optional[str]]] = []
        self.socket = Path("/private/tmp/fabric-acceptance/1/driver.sock")
        self.row = types.SimpleNamespace(in_app_steps=[], notes=[])
        self.row.note = self.row.notes.append

    def ax(self, *arguments: str, check: bool = True, backend: Optional[str] = None, quick: bool = False) -> Any:
        self.asked.append((arguments, backend))
        if arguments[0] == "press-pick":
            return subprocess.CompletedProcess(["axdrive", *arguments], 0, "press-pick: ok\n", "")
        status, out, err = self.answers.pop(0) if len(self.answers) > 1 else self.answers[0]
        return subprocess.CompletedProcess(["axdrive", *arguments], status, out, err)

    def in_app_step(self, *arguments: Any) -> Any:
        return kit.App.in_app_step(self, *arguments)  # type: ignore[arg-type]


class BuiltMenuStep(unittest.TestCase):
    def pick(self, app: StandIn, timeout: float = 8) -> Any:
        with mock.patch.object(kit.time, "sleep", lambda seconds: None):
            try:
                return kit.App.in_app_built_menu(app, "label=Add", "Add Email Address…", "the Add menu",  # type: ignore[arg-type]
                                                 timeout=timeout)
            except kit.Fail as failure:
                return failure

    def test_waits_through_no_menu_yet_and_returns_the_pick(self) -> None:
        # Arrange
        app = StandIn([(3, "", "pressing X has built no menu yet\n"), (3, "", "…\n"), (0, PICKED + "\n", "")])

        # Act
        answer = self.pick(app)

        # Assert
        self.assertEqual(answer["item"], "Add Email Address…")
        self.assertEqual(app.asked[0], (("press-pick", "label=Add", "Add Email Address…"), backends.IN_APP))
        self.assertEqual([a for a, _ in app.asked[1:]], [("pressed-menu",)] * 3)
        self.assertTrue(all(backend == backends.IN_APP for _, backend in app.asked))
        self.assertEqual(len(app.row.in_app_steps), 1)
        self.assertIn("taken at AppKit's pop-up call", app.row.in_app_steps[0])
        self.assertTrue(any(n.startswith("step done in-app: ") for n in app.row.notes))
        self.assertTrue(any("Add Phone Number…" in n for n in app.row.notes))

    def test_a_refusal_fails_at_once_with_the_apps_words(self) -> None:
        # Arrange
        app = StandIn([(4, "", "the menu pressing X built: the menu item Add Email Address… is disabled\n")])

        # Act
        outcome = self.pick(app)

        # Assert
        self.assertIsInstance(outcome, kit.Fail)
        self.assertIn("is disabled", str(outcome))
        self.assertEqual(len(app.asked), 2)

    def test_no_menu_within_the_bound_fails(self) -> None:
        # Arrange
        app = StandIn([(3, "", "pressing X has built no menu yet\n")])

        # Act
        outcome = self.pick(app, timeout=-1)

        # Assert
        self.assertIsInstance(outcome, kit.Fail)
        self.assertIn("has built no menu yet", str(outcome))


if __name__ == "__main__":
    unittest.main()
