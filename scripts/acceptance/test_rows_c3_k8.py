"""K8 and C3 after the 2026-11-17 22:10 to 23:07 run (OWNER rows). K8: with the right card open as the window narrows to
960 pt, DESIGN.md has the card take the conversation card's place first (the list pane stays); the row judged it by the
rule for a card OPENED below 1100 pt and failed on a header the design hides. C3: a received picture opens in Fabric's
own viewer over the window; the row closes it before going on. No app runs: stand-ins answer the frames and the viewer.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_rows_c3_k8.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_c3 as c3  # noqa: E402
import rows_k8 as k8  # noqa: E402
from kit import Fail  # noqa: E402


class Row:
    def __init__(self) -> None:
        self.notes: List[str] = []

    def note(self, words: str) -> None:
        self.notes.append(words)

    def wait(self, what: str, done: Callable[[], Any], timeout: float = 0, interval: float = 0) -> Any:
        found = done()
        if not found:
            raise Fail(f"{what} did not happen within {timeout} s")
        return found


# The window at 960 x 700 at (0, 317): the rail 72 wide below the 40 pt band, the list pane 260 wide.
WINDOW = (0.0, 317.0, 960.0, 700.0)
RAIL = (0.0, 357.0, 72.0, 660.0)
LIST = (72.0, 357.0, 260.0, 660.0)


def frames(header: Optional[tuple], profile: Optional[tuple], listed: Optional[tuple] = LIST) -> Dict[str, Any]:
    return {"window": WINDOW, "rail": RAIL, "list": listed, "header": header, "box": None, "profile": profile}


class K8RightCardInTheConversationsPlace(unittest.TestCase):
    def judge(self, shown: Dict[str, Any]) -> List[str]:
        with mock.patch.object(k8, "parts", lambda app, name: shown), mock.patch.object(k8, "keep_tree", lambda *a: None):
            return k8.judge_in_place(Row(), object(), "Layout", "960 x 700 with the right card", 0)

    def test_the_card_filling_the_conversations_place_beside_the_list_holds(self) -> None:
        self.assertEqual(self.judge(frames(header=None, profile=(332.0, 357.0, 628.0, 660.0))), [])

    def test_a_conversation_header_still_shown_beside_the_card_is_not_this_layout(self) -> None:
        with self.assertRaises(Fail) as raised:
            self.judge(frames(header=(332.0, 357.0, 228.0, 87.0), profile=(560.0, 357.0, 400.0, 660.0)))
        self.assertIn("without the conversation header", str(raised.exception))

    def test_a_card_of_its_own_width_at_the_trailing_edge_does_not_take_the_place(self) -> None:
        problems = self.judge(frames(header=None, profile=(560.0, 357.0, 400.0, 660.0)))
        self.assertTrue(any("in the conversation card's place" in p for p in problems), problems)


class C3ViewerClosed(unittest.TestCase):
    def test_the_viewer_is_closed_with_its_close_button_and_the_conversation_comes_back(self) -> None:
        state = {"open": True, "pressed": []}
        named = lambda app: "peer-picture.png" if state["open"] else None  # noqa: E731

        def press(app: Any, label: str) -> bool:
            state["pressed"].append(label)
            state["open"] = False
            return True

        problems: List[str] = []
        with mock.patch.object(c3.c2, "viewer_named", named), mock.patch.object(c3.c2, "press_viewer", press):
            c3.close_viewer(Row(), object(), problems)
        self.assertEqual(state["pressed"], ["Close"])
        self.assertEqual(problems, [])

    def test_a_viewer_that_stays_is_a_problem(self) -> None:
        problems: List[str] = []
        with mock.patch.object(c3.c2, "viewer_named", lambda app: "peer-picture.png"), \
                mock.patch.object(c3.c2, "press_viewer", lambda app, label: True):
            c3.close_viewer(Row(), object(), problems)
        self.assertTrue(problems and "the viewer's Close" in problems[0], problems)

    def test_no_viewer_means_nothing_is_pressed(self) -> None:
        pressed: List[str] = []
        with mock.patch.object(c3.c2, "viewer_named", lambda app: None), \
                mock.patch.object(c3.c2, "press_viewer", lambda app, label: pressed.append(label) or True):
            c3.close_viewer(Row(), object(), [])
        self.assertEqual(pressed, [])


class K8MeasuresTheCardItself(unittest.TestCase):
    """The right card at 960 x 700 as instance 59's kept tree gave it on b390ae3425: the card group at the band, its
    header (heading and Close) in its top 44 pt, the profile's body below."""

    NODES: List[Dict[str, Any]] = [
        {"path": "w0", "role": "AXWindow", "title": "Layout", "description": "", "frame": [0, 317, 960, 700]},
        {"path": "w0/1/0", "role": "AXGroup", "title": "", "description": "Navigation", "frame": [0, 357, 72, 660]},
        {"path": "w0/1/5", "role": "AXGroup", "title": "", "description": "", "frame": [332, 357, 628, 612]},
        {"path": "w0/1/5/0", "role": "AXGroup", "title": "", "description": "Profile", "frame": [332, 401, 628, 568]},
        {"path": "w0/1/5/1", "role": "AXHeading", "title": "", "description": "", "frame": [347, 367, 556, 24]},
        {"path": "w0/1/5/2", "role": "AXButton", "title": "", "description": "Close", "frame": [919, 366.5, 29.5, 26]},
    ]

    def test_the_card_is_the_group_around_the_profiles_body(self) -> None:
        self.assertEqual(k8.right_card(self.NODES)["path"], "w0/1/5")

    def test_the_card_meets_the_band_in_the_conversations_place(self) -> None:
        app = mock.Mock()
        app.tree.return_value = self.NODES
        with mock.patch.object(k8, "pane", lambda nodes: {"frame": list(LIST)}):
            shown = k8.parts(app, "Layout")
        self.assertEqual(shown["profile"], (332, 357, 628, 612))
        with mock.patch.object(k8, "parts", lambda app, name: shown), mock.patch.object(k8, "keep_tree", lambda *a: None):
            self.assertEqual(k8.judge_in_place(Row(), app, "Layout", "960 x 700 with the right card", 0), [])

    def test_a_body_without_a_group_around_it_is_measured_itself(self) -> None:
        body = dict(self.NODES[3], path="w0/9")
        self.assertEqual(k8.right_card([body]), body)


if __name__ == "__main__":
    unittest.main()
