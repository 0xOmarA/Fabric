"""B45 judges the frames of opening and closing a thread (the owner's R13): the thread's message drawn in every frame
with its top within a point passes; a frame that moves it or does not draw it fails.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b45_thread_keeps_place.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b45 as b45  # noqa: E402

TAG = "ab12"
WORDS = f"the message with a thread {TAG}"


def tick(number: int, top: float = 0.0, drawn: bool = True) -> dict:
    rows = [{"label": f"bob, a long message before {TAG}", "frame": [260.0, top - 120.0, 700.0, 60.0]}]
    if drawn:
        rows.append({"label": f"bob, {WORDS}, 10:02", "frame": [260.0, top - 40.0, 700.0, 40.0]})
    return {"tick": number, "rows": rows}


class FrameTests(unittest.TestCase):
    def test_a_message_that_stays_within_a_point_passes(self) -> None:
        ticks = [tick(1, 500.0), tick(2, 500.4), tick(3, 499.6)]
        self.assertEqual(b45.top_of(ticks[0], WORDS, TAG), 500.0)
        self.assertEqual(b45.judge(ticks, WORDS, TAG, 500.0, "opening")[0], [])

    def test_a_message_that_jumps_or_vanishes_fails(self) -> None:
        problems = b45.judge([tick(1, 500.0), tick(2, 380.0), tick(3, drawn=False)], WORDS, TAG, 500.0, "opening")[0]
        self.assertEqual(len(problems), 2)
        self.assertIn("not drawn in 1 of 3", problems[0])
        self.assertIn("moved in 1 of 3", problems[1])

    def test_the_cards_root_cannot_stand_in_for_the_conversations_root(self) -> None:
        frame = tick(1, 500.0)
        root = frame["rows"][-1]
        frame["rows"].insert(0, {"label": root["label"], "frame": [960.0, 550.0, 320.0, 40.0]})
        self.assertEqual(b45.top_of(frame, WORDS, TAG), 500.0)
        root["shown"] = False
        self.assertIsNone(b45.top_of(frame, WORDS, TAG))



class CloseTests(unittest.TestCase):
    """The card's close as the window read it on develop c352f0dd71: "Close Thread" beside Thread Actions, in the
    card's own group; the composer's buttons inside the card are not it."""

    def test_the_card_and_close_are_read_from_one_tree(self) -> None:
        """A sibling disappears between reads and shifts the whole card, with Close present throughout."""
        before = [{"role": "AXGroup", "path": "w0/1/26/0", "description": "Thread, 1 reply"},
                  {"role": "AXButton", "path": "w0/1/26/4", "description": "Close Thread", "enabled": True}]
        after = [{**node, "path": node["path"].replace("/26/", "/25/")} for node in before]
        app = Mock()
        app.tree.side_effect = [before, after]

        self.assertEqual(b45.card_close(app), before[1])
        app.tree.assert_called_once_with()

    def test_the_cards_close_thread_is_found_and_nothing_else(self) -> None:
        nodes = [{"role": "AXGroup", "path": "w0/1/26/0", "title": "", "description": "Thread, \u20681 reply\u2069"},
                 {"role": "AXButton", "path": "w0/1/26/0/17", "title": "", "description": "Send"},
                 {"role": "AXButton", "path": "w0/1/26/3", "title": "", "description": "Thread Actions"},
                 {"role": "AXButton", "path": "w0/1/26/4", "title": "", "description": "Close Thread", "enabled": True},
                 {"role": "AXButton", "path": "w0/2/0", "title": "", "description": "Close Thread", "enabled": True}]

        class Copy:
            def tree(self) -> list:
                return nodes

        self.assertEqual(b45.card_close(Copy())["path"], "w0/1/26/4")  # type: ignore[arg-type,index]
        self.assertIsNone(b45.card_close(type("Bare", (), {"tree": lambda self: nodes[:3]})()))  # type: ignore[arg-type]

if __name__ == "__main__":
    unittest.main()
