"""B46 judges a conversation opened with unread messages (the owner's R10): every frame from the first that shows it
draws the first unread message and not the newest, and the New line stands above the first unread; opening at the end,
or jumping there, fails.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b46_first_unread.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b46 as b46  # noqa: E402

FIRST, NEWEST = "unread message 0 ab12", "unread message 59 ab12"
ROOM = "!unread:example.org"


def tick(number: int, *labels: str) -> dict:
    return {"tick": number, "rows": [{"label": f"bob, {label}", "room": ROOM if "ab12" in label else "!other:example.org", "event": label}
                                       for label in labels]}


class FrameTests(unittest.TestCase):
    def test_opening_at_the_first_unread_passes(self) -> None:
        ticks = [tick(1, "the other room"), tick(2, FIRST, "unread message 1 ab12"), tick(3, FIRST, "unread message 1 ab12")]
        self.assertEqual(b46.judge(ticks, ROOM, FIRST, NEWEST)[0], [])

    def test_opening_at_the_end_then_jumping_back_fails(self) -> None:
        ticks = [tick(1, "unread message 58 ab12", NEWEST), tick(2, FIRST)]
        problems = b46.judge(ticks, ROOM, FIRST, NEWEST)[0]
        self.assertEqual(len(problems), 2)

    def test_a_thread_copy_cannot_supply_the_first_unread(self) -> None:
        frame = tick(1, "alice read up to here ab12", FIRST)
        frame["rows"][-1]["thread"] = "$root:example.org"
        self.assertIn("did not draw the first", b46.judge([frame], ROOM, FIRST, NEWEST)[0][0])


class NewLineTests(unittest.TestCase):
    def test_the_new_line_above_the_first_unread_passes_and_below_fails(self) -> None:
        table = {"role": "AXTable", "path": "w0/3", "title": "", "description": "Messages"}
        line = {"role": "AXStaticText", "path": "w0/3/2", "title": "", "description": "New", "frame": [300.0, 200.0, 40.0, 16.0]}
        message = {"role": "AXCell", "path": "w0/3/3", "title": "", "description": f"bob, {FIRST}, 10:02", "frame": [260.0, 220.0, 700.0, 40.0]}
        self.assertTrue(b46.new_line_above([table, line, message], FIRST)[0])
        low = dict(line, frame=[300.0, 400.0, 40.0, 16.0])
        self.assertFalse(b46.new_line_above([table, low, message], FIRST)[0])
        self.assertFalse(b46.new_line_above([table, message], FIRST)[0])

    def test_the_conversation_lists_preview_is_never_taken_for_the_message(self) -> None:
        preview = {"role": "AXCell", "path": "w0/1/4", "title": "", "description": f"Unread room, {FIRST}", "frame": [10.0, 500.0, 240.0, 40.0]}
        new = {"role": "AXStaticText", "path": "w0/1/5", "title": "", "description": "New", "frame": [10.0, 100.0, 40.0, 16.0]}
        table = {"role": "AXTable", "path": "w0/3", "title": "", "description": "Messages"}
        self.assertFalse(b46.new_line_above([new, preview, table], FIRST)[0])

    def test_the_thread_cards_new_line_cannot_supply_the_conversations(self) -> None:
        card = {"role": "AXGroup", "path": "w0/2", "description": "Thread"}
        thread_table = {"role": "AXTable", "path": "w0/2/1", "description": "Messages"}
        line = {"role": "AXStaticText", "path": "w0/2/1/1", "description": "New", "frame": [0, 100, 40, 16]}
        copy = {"role": "AXCell", "path": "w0/2/1/2", "description": FIRST, "frame": [0, 120, 40, 16]}
        table = {"role": "AXTable", "path": "w0/3", "description": "Messages"}
        self.assertFalse(b46.new_line_above([card, thread_table, line, copy, table], FIRST)[0])


if __name__ == "__main__":
    unittest.main()
