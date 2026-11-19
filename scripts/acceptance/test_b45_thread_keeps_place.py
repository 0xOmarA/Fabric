"""B45 judges the frames of opening and closing a thread (the owner's R13): the thread's message drawn in every frame
with its top within a point passes; a frame that moves it or does not draw it fails.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b45_thread_keeps_place.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b45 as b45  # noqa: E402

WORDS = "the message with a thread ab12"


def tick(number: int, top: float = 0.0, drawn: bool = True) -> dict:
    rows = [{"label": "bob, a long message", "frame": [260.0, top - 120.0, 700.0, 60.0]}]
    if drawn:
        rows.append({"label": f"bob, {WORDS}, 10:02", "frame": [260.0, top - 40.0, 700.0, 40.0]})
    return {"tick": number, "rows": rows}


class FrameTests(unittest.TestCase):
    def test_a_message_that_stays_within_a_point_passes(self) -> None:
        ticks = [tick(1, 500.0), tick(2, 500.4), tick(3, 499.6)]
        self.assertEqual(b45.top_of(ticks[0], WORDS), 500.0)
        self.assertEqual(b45.judge(ticks, WORDS, 500.0, "opening")[0], [])

    def test_a_message_that_jumps_or_vanishes_fails(self) -> None:
        problems = b45.judge([tick(1, 500.0), tick(2, 380.0), tick(3, drawn=False)], WORDS, 500.0, "opening")[0]
        self.assertEqual(len(problems), 2)
        self.assertIn("not drawn in 1 of 3", problems[0])
        self.assertIn("moved in 1 of 3", problems[1])



class CloseTests(unittest.TestCase):
    """The card's close as the window read it on develop c352f0dd71: "Close Thread" beside Thread Actions, in the
    card's own group; the composer's buttons inside the card are not it."""

    def test_the_cards_close_thread_is_found_and_nothing_else(self) -> None:
        nodes = [{"role": "AXGroup", "path": "w0/1/26/0", "title": "", "description": "Thread, \u20681 reply\u2069"},
                 {"role": "AXButton", "path": "w0/1/26/0/17", "title": "", "description": "Send"},
                 {"role": "AXButton", "path": "w0/1/26/3", "title": "", "description": "Thread Actions"},
                 {"role": "AXButton", "path": "w0/1/26/4", "title": "", "description": "Close Thread"},
                 {"role": "AXButton", "path": "w0/2/0", "title": "", "description": "Close Thread"}]

        class Copy:
            def tree(self) -> list:
                return nodes

        self.assertEqual(b45.card_close(Copy())["path"], "w0/1/26/4")  # type: ignore[arg-type,index]
        self.assertIsNone(b45.card_close(type("Bare", (), {"tree": lambda self: nodes[:3]})()))  # type: ignore[arg-type]

if __name__ == "__main__":
    unittest.main()
