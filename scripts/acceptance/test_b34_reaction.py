"""B34 judges a reaction taken back in an encrypted conversation (the owner's R19): the same rows before and after, no
row of the reactor's on a second Fabric, only a reaction and its redaction at the nio peer, and no rise of its
notification count pass; a placeholder row, a deleted encrypted event, a message event or a rising count fail.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b34_reaction.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b34 as b34  # noqa: E402

ALICE = "@alice:localhost"
BEFORE = ["Today", "bob, the plan for spring, 10:02"]


def event(event_id: str, kind: str, redacted: bool = False, sender: str = ALICE) -> Dict[str, Any]:
    source: Dict[str, Any] = {"type": kind, "content": {}}
    if redacted:
        source["unsigned"] = {"redacted_because": {"type": "m.room.redaction"}}
    return {"event_id": event_id, "sender": sender, "type": kind, "source": source}


class WindowTests(unittest.TestCase):
    def test_the_same_rows_pass(self) -> None:
        self.assertEqual(b34.window_problems(BEFORE, BEFORE, "after"), [])

    def test_a_placeholder_row_fails_twice(self) -> None:
        problems = b34.window_problems(BEFORE, BEFORE + ["alice, This message was deleted, 10:03"], "after")
        self.assertEqual(len(problems), 2)
        self.assertIn("3 row(s)", problems[0])
        self.assertIn("deleted or unreadable", problems[1])

    def test_a_second_fabric_shows_no_row_of_the_reactors(self) -> None:
        self.assertEqual(b34.second_fabric_problems(BEFORE, "alice"), [])
        problems = b34.second_fabric_problems(BEFORE + ["alice, Asking your devices for this message's key"], "alice")
        self.assertEqual(len(problems), 2)


class NioTests(unittest.TestCase):
    def test_a_reaction_and_its_redaction_pass(self) -> None:
        timeline = [event("$m", "m.room.message", sender="@bob:localhost"), event("$r", "m.reaction", redacted=True),
                    event("$x", "m.room.redaction")]
        self.assertEqual(b34.nio_problems(timeline, ALICE, "$r"), [])

    def test_a_deleted_encrypted_reaction_is_a_placeholder(self) -> None:
        problems = b34.nio_problems([event("$r", "m.room.encrypted", redacted=True), event("$x", "m.room.redaction")],
                                    ALICE, "$r")
        self.assertEqual(len(problems), 1)
        self.assertIn("shows as a deleted message", problems[0])

    def test_a_message_event_or_a_missing_reaction_fails(self) -> None:
        problems = b34.nio_problems([event("$m", "m.room.message")], ALICE, "$r")
        self.assertIn("holds no event $r", problems[0])
        self.assertIn("a message event $m", problems[1])


class CountTests(unittest.TestCase):
    def test_a_rising_count_fails_and_an_equal_one_passes(self) -> None:
        self.assertEqual(b34.count_problems(1, 1), [])
        self.assertIn("rose from 1 to 2", b34.count_problems(1, 2)[0])


if __name__ == "__main__":
    unittest.main()
