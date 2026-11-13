"""The runner's Quit step (`App.quit`) against an app that asks before it quits, as Fabric may: "Quit Fabric?" over a box
that holds work (a sheet on the box's sheet, named by its title, with Cancel and Quit), then the notifications dialog
(Quit Anyway) when quitting would stop notifications. The step answers each question once with the button that quits,
inside that question's sheet, and keeps the app's words. A press the app does not answer in the driver's time (AXError
-25204, as "Quit Fabric?"'s Quit answers on a real copy, whose press starts the quit) is judged by whether the app ends.

The app is a stand-in for the outside driver's reads and presses, on a clock of its own: the step's sleeps move that
clock, so no check waits on real time.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_quit.py
"""

from __future__ import annotations

import sys
import types
import unittest
from pathlib import Path
from typing import Any, Dict, List, Optional
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import backends  # noqa: E402
import kit  # noqa: E402

FORM = [{"path": "w0/4", "role": "AXSheet", "title": "New Room"},
        {"path": "w0/4/0", "role": "AXStaticText", "value": "New Room"},
        {"path": "w0/4/1", "role": "AXButton", "title": "Cancel"},
        {"path": "w0/4/2", "role": "AXButton", "title": "Create"}]
QUIT_FABRIC = [{"path": "w0/4/3", "role": "AXSheet", "title": "Quit Fabric?"},
               {"path": "w0/4/3/0", "role": "AXStaticText", "value": "Quit Fabric?"},
               {"path": "w0/4/3/1", "role": "AXStaticText",
                "value": "The room you were setting up has not been created. If you quit, it is lost."},
               {"path": "w0/4/3/2", "role": "AXButton", "title": "Cancel"},
               {"path": "w0/4/3/3", "role": "AXButton", "title": "Quit"}]
NOTIFICATIONS = [{"path": "w0/5", "role": "AXSheet", "title": "Fabric can't notify you while it's closed"},
                 {"path": "w0/5/0", "role": "AXStaticText", "value": "Fabric can't notify you while it's closed"},
                 {"path": "w0/5/1", "role": "AXButton", "title": "Cancel"},
                 {"path": "w0/5/2", "role": "AXButton", "title": "Quit Anyway"}]


class AskingApp(kit.App):
    """An app that, once Quit is chosen from its menu, shows `questions` one after another (each a list of tree nodes)
    and ends when the last is answered by its quitting button; a press anywhere else changes nothing."""

    def __init__(self, questions: List[List[Dict[str, Any]]], quitting: List[str], busy: str = "", ends: bool = True):
        row = types.SimpleNamespace(driver=backends.OUTSIDE, id="R1", measures=False, driver_check=None, comparison=None,
                                    bundle="/nowhere/Fabric.app", notes=[])
        row.note = row.notes.append
        super().__init__(row, 4242)  # type: ignore[arg-type]
        self.questions = questions
        self.quitting = quitting
        self.chosen = False
        self.ended = False
        self.presses: List[str] = []
        # What the driver answers each press (empty: done), and whether a press of the quitting button ends the app.
        self.busy = busy
        self.ends = ends

    def menu(self, path: str) -> None:
        self.chosen = path == "Fabric/Quit Fabric"
        self.ended = self.chosen and not self.questions

    def alive(self) -> bool:
        return not self.ended

    def tree(self, depth: int = 60) -> List[Dict[str, Any]]:
        shown = self.questions[0] if self.chosen and self.questions else []
        return [{"path": "w0", "role": "AXWindow", "title": "Fabric"}] + FORM + shown

    def find(self, role: Optional[str] = None, label: Optional[str] = None, subrole: Optional[str] = None,
             exact: Optional[str] = None, within: Optional[str] = None, quick: bool = False) -> Optional[Dict[str, Any]]:
        return kit.first_match(self.tree(), role=role, label=label, subrole=subrole, exact=exact, within=within)

    def press_to_quit(self, query: str) -> str:
        self.presses.append(query)
        parts = dict(part.split("=", 1) for part in query.split(";"))
        node = self.find(role=parts.get("role"), exact=parts.get("exact"), within=parts.get("within"))
        if node is None or not self.questions or node not in self.questions[0] or parts["exact"] != self.quitting[0]:
            return self.busy
        if self.ends:
            self.questions.pop(0)
            self.quitting.pop(0)
            self.ended = not self.questions
        return self.busy


class QuitStep(unittest.TestCase):
    def setUp(self) -> None:
        self.now = 0.0

        def sleep(seconds: float) -> None:
            self.now += seconds

        for patch in (mock.patch.object(kit, "plist_value", lambda bundle, key: "Fabric"),
                      mock.patch.object(kit.time, "monotonic", lambda: self.now),
                      mock.patch.object(kit.time, "sleep", sleep)):
            patch.start()
            self.addCleanup(patch.stop)

    def test_quit_over_a_box_that_holds_work_presses_quit_in_the_question_and_keeps_its_words(self) -> None:
        # Arrange
        app = AskingApp([QUIT_FABRIC], ["Quit"])

        # Act
        app.quit()

        # Assert
        self.assertTrue(app.ended)
        self.assertEqual(app.presses, ["role=AXButton;exact=Quit;within=w0/4/3"])
        words = "Quit Fabric? The room you were setting up has not been created. If you quit, it is lost."
        self.assertEqual(app.asked, words)
        self.assertEqual(app.row.notes, [f"Quit first asked: “{words}”; answered Quit"])

    def test_both_questions_are_answered_in_the_order_the_app_asks_them(self) -> None:
        # Arrange
        app = AskingApp([QUIT_FABRIC, NOTIFICATIONS], ["Quit", "Quit Anyway"])

        # Act
        app.quit()

        # Assert
        self.assertTrue(app.ended)
        self.assertEqual(app.presses, ["role=AXButton;exact=Quit;within=w0/4/3", "role=AXButton;exact=Quit Anyway"])
        self.assertEqual(app.row.notes[1], "Quit then asked: “Fabric can't notify you while it's closed”; answered Quit Anyway")
        self.assertTrue(app.asked.endswith("If you quit, it is lost. Fabric can't notify you while it's closed"), app.asked)

    def test_the_notifications_dialog_alone_is_answered_as_before(self) -> None:
        # Arrange
        app = AskingApp([NOTIFICATIONS], ["Quit Anyway"])

        # Act
        app.quit()

        # Assert
        self.assertEqual(app.presses, ["role=AXButton;exact=Quit Anyway"])
        self.assertEqual(app.asked, "Fabric can't notify you while it's closed")
        self.assertEqual(app.row.notes, ["Quit first asked: “Fabric can't notify you while it's closed”; answered Quit Anyway"])

    def test_a_quit_that_asks_nothing_presses_nothing(self) -> None:
        # Arrange
        app = AskingApp([], [])

        # Act
        app.quit()

        # Assert
        self.assertEqual((app.presses, app.asked, app.row.notes), ([], None, []))

    def test_an_app_still_running_after_its_question_fails_the_step_within_its_bound(self) -> None:
        # Arrange: the app asks something whose quitting button the step does not know.
        app = AskingApp([[{"path": "w0/6", "role": "AXSheet", "title": "Other"},
                          {"path": "w0/6/0", "role": "AXButton", "title": "Stay"}]], ["Leave"])

        # Act
        with self.assertRaises(kit.Fail) as failure:
            app.quit(timeout=5)

        # Assert
        self.assertIn("did not happen within 5 s", str(failure.exception))
        self.assertLessEqual(self.now, 5.5)
        self.assertEqual(app.presses, [])


    def test_the_question_named_by_its_sheet_alone_is_quoted_with_its_name(self) -> None:
        # Arrange: as on a real copy, the sheet's title is its name and not one of its texts.
        untitled = [node for node in QUIT_FABRIC if node.get("value") != "Quit Fabric?"]
        app = AskingApp([untitled], ["Quit"])

        # Act
        app.quit()

        # Assert
        self.assertEqual(app.asked, "Quit Fabric? The room you were setting up has not been created. If you quit, it is lost.")

    def test_a_press_the_quitting_app_does_not_answer_is_judged_by_the_app_ending(self) -> None:
        # Arrange
        busy = "press failed: AXError -25204"
        app = AskingApp([QUIT_FABRIC], ["Quit"], busy=busy)

        # Act
        app.quit()

        # Assert
        self.assertTrue(app.ended)
        self.assertEqual(app.presses, ["role=AXButton;exact=Quit;within=w0/4/3"])
        self.assertIn(f"the press of Quit got no answer from the app ({busy}); the step waits for the app to end", app.row.notes)

    def test_an_unanswered_press_of_an_app_that_stays_fails_within_the_bound_naming_the_press(self) -> None:
        # Arrange
        app = AskingApp([QUIT_FABRIC], ["Quit"], busy="press failed: AXError -25204", ends=False)

        # Act
        with self.assertRaises(kit.Fail) as failure:
            app.quit(timeout=5)

        # Assert
        self.assertIn("did not happen within 5 s (the press of Quit: press failed: AXError -25204)", str(failure.exception))
        self.assertLessEqual(self.now, 5.5)
        self.assertEqual(app.presses, ["role=AXButton;exact=Quit;within=w0/4/3"])


if __name__ == "__main__":
    unittest.main()
