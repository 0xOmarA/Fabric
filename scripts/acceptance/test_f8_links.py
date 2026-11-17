"""F8 judges a program's links to messages (the owner's message links): the link read_messages gave reads back the same
event, conversation and link, held; another event, conversation or link fails; a link into a hidden conversation passes
only when it answers exactly as a link into none. Links of Fabric's form are rewritten to other messages with their
escaping kept.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_f8_links.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402
import rows_f8 as f8  # noqa: E402

ROOM, EVENT = "!plain:localhost", "$first:localhost"
LINK = "https://matrix.to/#/!plain:localhost/$first:localhost?via=localhost"


def found(event: str = EVENT, room: str = ROOM, link: str = LINK, held: bool = True) -> Dict[str, Any]:
    return {"is_error": False, "structured": {"conversation": {"id": room, "name": "Plain"},
                                              "message": {"id": event, "link": link}, "held": held}, "content": []}


def refused(code: str, text: str) -> Dict[str, Any]:
    return {"is_error": True, "structured": {}, "content": [{"type": "text", "text": f"{code}: {text}"}],
            "meta": {"app.fabric/error": {"code": code}}}


class LinkTests(unittest.TestCase):
    def test_a_link_is_rewritten_in_its_own_form(self) -> None:
        self.assertEqual(f8.relinked(LINK, ROOM, EVENT, "!other:localhost", "$x:localhost"),
                         "https://matrix.to/#/!other:localhost/$x:localhost?via=localhost")
        escaped = "https://matrix.to/#/%21plain%3Alocalhost/%24first%3Alocalhost"
        self.assertEqual(f8.relinked(escaped, ROOM, EVENT, "!other:localhost", "$x:localhost"),
                         "https://matrix.to/#/%21other%3Alocalhost/%24x%3Alocalhost")

    def test_a_link_that_names_neither_cannot_be_rewritten(self) -> None:
        with self.assertRaises(kit.Fail):
            f8.relinked("https://matrix.to/#/!else:localhost/$y:localhost", ROOM, EVENT, "!o:l", "$x:l")


class RoundTripTests(unittest.TestCase):
    def test_the_same_message_conversation_and_link_held_passes(self) -> None:
        self.assertEqual(f8.judge_round_trip(LINK, ROOM, EVENT, found()), [])

    def test_another_message_another_conversation_or_link_or_not_held_fails(self) -> None:
        self.assertIn("answered the message $newest", f8.judge_round_trip(LINK, ROOM, EVENT, found(event="$newest"))[0])
        self.assertIn("answered the conversation", f8.judge_round_trip(LINK, ROOM, EVENT, found(room="!other:l"))[0])
        self.assertIn("carries the link", f8.judge_round_trip(LINK, ROOM, EVENT, found(link="https://x"))[0])
        self.assertIn("not held", f8.judge_round_trip(LINK, ROOM, EVENT, found(held=False))[0])
        self.assertIn("was refused", f8.judge_round_trip(LINK, ROOM, EVENT, refused("event_not_found", "no"))[0])


class HiddenTests(unittest.TestCase):
    NOWHERE = refused("conversation_not_found", "No conversation !nothere:localhost for this account.")

    def test_a_hidden_conversation_that_answers_as_none_passes(self) -> None:
        hidden = refused("conversation_not_found", "No conversation !secret:localhost for this account.")
        self.assertEqual(f8.judge_hidden("the hidden one", hidden, self.NOWHERE), [])

    def test_a_hidden_conversation_told_apart_or_answered_fails(self) -> None:
        told = refused("conversation_not_found", "The conversation !secret:localhost is hidden from this program.")
        self.assertIn("can tell them apart", f8.judge_hidden("the hidden one", told, self.NOWHERE)[0])
        other = refused("event_not_found", "No message $x:localhost.")
        self.assertIn("not both conversation_not_found", f8.judge_hidden("the hidden one", other, self.NOWHERE)[0])
        self.assertIn("answered a message", f8.judge_hidden("the hidden one", found(), self.NOWHERE)[0])


if __name__ == "__main__":
    unittest.main()
