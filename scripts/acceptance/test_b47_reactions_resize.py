"""B47 judges the frames of a resize (the owner's R12): reactions inside their row, under their own text and at its
leading edge pass; reactions over the text, outside the row or shifted sideways fail, and a recording with no reacted
message fails.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b47_reactions_resize.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b47 as b47  # noqa: E402


ROOM = "!resize:example.org"


def state(reactions: list, text: list = None, frame: list = None) -> dict:  # type: ignore[assignment]
    return {"room": ROOM, "label": "bob, a long message", "frame": frame or [260.0, 300.0, 700.0, 120.0],
            "parts": [{"name": "text", "frame": text or [316.0, 350.0, 600.0, 60.0]},
                      {"name": "reactions", "frame": reactions}]}


class FrameTests(unittest.TestCase):
    def test_reactions_under_their_text_pass(self) -> None:
        tick = {"tick": 1, "rows": [state([316.0, 310.0, 300.0, 28.0])]}
        self.assertEqual(b47.misplaced(tick), [])
        self.assertEqual(b47.judge([tick], "resizing", ROOM)[0], [])

    def test_reactions_over_the_text_outside_the_row_or_shifted_fail(self) -> None:
        for reactions in ([316.0, 360.0, 300.0, 28.0], [316.0, 250.0, 300.0, 28.0], [340.0, 310.0, 300.0, 28.0]):
            self.assertEqual(len(b47.misplaced({"tick": 1, "rows": [state(reactions)]})), 1, reactions)

    def test_a_recording_without_reactions_fails(self) -> None:
        self.assertIn("no frame drew a message with reactions", b47.judge([{"tick": 1, "rows": []}], "resizing", ROOM)[0][0])

    def test_reactions_on_a_card_copy_do_not_count_as_conversation_rows(self) -> None:
        copy = dict(state([316.0, 310.0, 300.0, 28.0]), thread="$root:example.org")
        self.assertIn("no frame drew a message with reactions", b47.judge([{"tick": 1, "rows": [copy]}], "resizing", ROOM)[0][0])


if __name__ == "__main__":
    unittest.main()
