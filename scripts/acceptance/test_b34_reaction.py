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
        self.assertEqual(b34.nio_problems(timeline, ALICE, "$r", "$m"), [])

    def test_a_deleted_encrypted_reaction_is_a_placeholder(self) -> None:
        problems = b34.nio_problems([event("$m", "m.room.message", sender="@bob:localhost"),
                                     event("$r", "m.room.encrypted", redacted=True), event("$x", "m.room.redaction")],
                                    ALICE, "$r", "$m")
        self.assertEqual(len(problems), 1)
        self.assertIn("shows as a deleted message", problems[0])

    def test_a_message_event_or_a_missing_reaction_fails(self) -> None:
        problems = b34.nio_problems([event("$b", "m.room.message", sender="@bob:localhost"), event("$m", "m.room.message")],
                                    ALICE, "$r", "$b")
        self.assertIn("holds no event $r", problems[0])
        self.assertIn("a message event $m", problems[1])


class TonightTests(unittest.TestCase):
    """The timeline bob's nio held on the real-window run of 2026-11-17 (develop 8f5e21166c): alice's join before bob's
    message, then her reaction, redacted, and its redaction."""

    TIMELINE = [{"event_id": "$KTd6kvGsiijw8F4uf4PEpVSo-y9ikEMXmXiMAB3S_AA", "sender": ALICE, "type": "m.room.member",
                 "source": {"type": "m.room.member", "content": {"membership": "join"}}},
                event("$plan", "m.room.message", sender="@bob:localhost"),
                event("$p3yRQla2H1yURVkUdav9Hmv12wc4SfPeCxGxQMFIcRw", "m.reaction", redacted=True),
                event("$mQ3GpVK9crS2Iepg8sqMUslfEPnMv-xPzuf90VrabQ4", "m.room.redaction")]
    REACTION = "$p3yRQla2H1yURVkUdav9Hmv12wc4SfPeCxGxQMFIcRw"

    def test_tonights_timeline_passes(self) -> None:
        self.assertEqual(b34.nio_problems(self.TIMELINE, ALICE, self.REACTION, "$plan"), [])

    def test_a_stray_message_or_encrypted_event_of_hers_after_the_start_fails(self) -> None:
        stray = self.TIMELINE + [event("$stray", "m.room.message")]
        self.assertIn("a message event $stray", b34.nio_problems(stray, ALICE, self.REACTION, "$plan")[0])
        sealed = self.TIMELINE + [event("$sealed", "m.room.encrypted")]
        self.assertIn("$sealed of type m.room.encrypted", b34.nio_problems(sealed, ALICE, self.REACTION, "$plan")[0])

    def test_no_start_in_the_timeline_fails(self) -> None:
        self.assertIn("to count from", b34.nio_problems(self.TIMELINE, ALICE, self.REACTION, "$gone")[0])


class RowWordsTests(unittest.TestCase):
    def test_a_row_without_a_name_reads_the_texts_inside_it(self) -> None:
        tree = [{"role": "AXTable", "path": "w0/1", "title": "", "description": "Messages"},
                {"role": "AXCell", "path": "w0/1/0", "title": "", "description": ""},
                {"role": "AXStaticText", "path": "w0/1/0/0", "title": "", "description": "", "value": "Today"},
                {"role": "AXCell", "path": "w0/1/1", "title": "", "description": "bob, the plan for spring, 10:02"}]
        self.assertEqual(b34.transcript_rows(tree), ["Today", "bob, the plan for spring, 10:02"])
class PillTests(unittest.TestCase):
    TRANSCRIPT = [{"role": "AXTable", "path": "w0/1", "title": "", "description": "Messages"},
                  {"role": "AXCell", "path": "w0/1/0", "title": "", "description": "bob, an older note, 9:58"},
                  {"role": "AXButton", "path": "w0/1/0/2", "title": "", "description": "Thumbs Up, 1", "actions": ["AXPress"]},
                  {"role": "AXCell", "path": "w0/1/1", "title": "", "description": "bob, the plan for spring, 10:02"},
                  {"role": "AXButton", "path": "w0/1/1/2", "title": "", "description": "Thumbs Up, 1", "actions": ["AXPress"]}]

    def test_the_pill_is_the_one_inside_the_messages_own_cell(self) -> None:
        self.assertEqual(b34.pill_in(self.TRANSCRIPT, "the plan for spring")["path"], "w0/1/1/2")  # type: ignore[index]
        self.assertIsNone(b34.pill_in(self.TRANSCRIPT, "a message nobody sent"))

    def test_the_conversation_lists_preview_of_the_message_is_not_its_cell(self) -> None:
        # The list's row names the room and its last message, and stands before the transcript in the window's tree.
        sidebar = [{"role": "AXOutline", "path": "w0/0", "title": "", "description": "Conversations"},
                   {"role": "AXCell", "path": "w0/0/0", "title": "", "description": "Reactions room, the plan for spring"}]
        self.assertEqual(b34.pill_in(sidebar + self.TRANSCRIPT, "the plan for spring")["path"], "w0/1/1/2")  # type: ignore[index]
        self.assertIsNone(b34.pill_in(sidebar, "the plan for spring"))


class CountTests(unittest.TestCase):
    def test_a_rising_count_fails_and_an_equal_one_passes(self) -> None:
        self.assertEqual(b34.count_problems(1, 1, 1), [])
        self.assertIn("rose from 1 to 2", b34.count_problems(1, 2, 1)[0])

    def test_a_count_left_above_where_it_was_after_the_reaction_is_taken_back_fails(self) -> None:
        problems = b34.count_problems(0, 0, 1)
        self.assertEqual(len(problems), 1)
        self.assertIn("is 1 after the reaction was taken back", problems[0])


if __name__ == "__main__":
    unittest.main()
