"""B33's two checks and its proxy's trimming (`rows_b33`): a conversation drawn from the pane's top fails, rows that
moved when older messages loaded above fail, and the trimmed sync answer keeps the newest events, moves the dropped
state into the room's state and points `prev_batch` before them. Stand-ins in the shapes the reads and the server give.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b33_short.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b33 as b33  # noqa: E402

NEWEST = ["newest 1 x", "newest 2 x", "newest 3 x"]
PANE = [332.0, 444.0, 944.0, 500.0]  # bottom at 944


def at_bottom(shift: float = 0.0) -> dict:
    return {w: [332.0, 824.0 + 40 * i + shift, 944.0, 40.0] for i, w in enumerate(NEWEST)}  # last ends at 944


class JudgeTests(unittest.TestCase):
    def test_a_conversation_at_the_bottom_that_stays_passes(self) -> None:
        self.assertEqual(b33.judge(PANE, at_bottom(), at_bottom(), NEWEST), [])

    def test_a_conversation_drawn_from_the_top_fails(self) -> None:
        top = {w: [332.0, 444.0 + 40 * i, 944.0, 40.0] for i, w in enumerate(NEWEST)}
        problems = b33.judge(PANE, top, top, NEWEST)
        self.assertEqual(len(problems), 1)
        self.assertIn("does not sit at the bottom of its pane: its newest message ends 380 pt above", problems[0])

    def test_messages_that_moved_when_older_ones_loaded_fail(self) -> None:
        problems = b33.judge(PANE, at_bottom(), at_bottom(shift=120.0), NEWEST)
        self.assertTrue(any("3 of 3 messages on screen moved" in p for p in problems))

    def test_an_unread_transcript_fails(self) -> None:
        self.assertTrue(b33.judge(None, {}, {}, NEWEST)[0].startswith("the transcript or its newest message was not read"))


class TrimTests(unittest.TestCase):
    def test_the_first_answer_keeps_the_newest_and_their_state(self) -> None:
        room = {"state": {"events": []}, "timeline": {"limited": False, "prev_batch": "s1", "events": [
            {"event_id": "$join", "type": "m.room.member", "state_key": "@alice:x", "content": {"membership": "join"}},
            {"event_id": "$old", "type": "m.room.message", "content": {"body": "older 40 x"}},
            {"event_id": "$n1", "type": "m.room.message", "content": {"body": "newest 1 x"}},
            {"event_id": "$n2", "type": "m.room.message", "content": {"body": "newest 2 x"}}]}}
        shaped = b33.trimmed(room, ["$n1", "$n2"], "t_before_n1")
        self.assertEqual([e["event_id"] for e in shaped["timeline"]["events"]], ["$n1", "$n2"])
        self.assertEqual([e["event_id"] for e in shaped["state"]["events"]], ["$join"])
        self.assertTrue(shaped["timeline"]["limited"])
        self.assertEqual(shaped["timeline"]["prev_batch"], "t_before_n1")


if __name__ == "__main__":
    unittest.main()
