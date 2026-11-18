"""D8's rule for what the app may send in clear into an encrypted room (DC 9.4; the owner's report R19, 2026-11-17):
an encrypted event, a redaction, and a reaction in its BARE form, whose content is exactly the annotation relation.
Tonight's reaction from the run on build 12 passes; the same reaction with anything more, and a clear message, are
clear text.

Run: /usr/bin/python3 -B -m unittest test_d8_clear_rule (in scripts/acceptance)
"""

from __future__ import annotations

import copy
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_d8  # noqa: E402

# The reaction D8 saw at 21:30 on build 12's sources (ids shortened only in the row's own log line).
TONIGHT = {
    "event_id": "$cyQ4x6QvOXcbrC5VsPhj4tMxhqx3jkitLdFJejA5igk",
    "type": "m.reaction",
    "sender": "@alice:localhost",
    "content": {"m.relates_to": {"event_id": "$T6p5zaAqHmXfisdzgi16FLIUTKtvrJe22ps5acwKUeA", "key": "👍️",
                                 "rel_type": "m.annotation"}},
}


def variant(**changes: object) -> dict:
    """Tonight's event with `changes` applied to its content."""
    event = copy.deepcopy(TONIGHT)
    event["content"].update(changes)
    return event


class ClearRule(unittest.TestCase):
    def test_tonights_bare_reaction_is_allowed_in_clear(self) -> None:
        # Arrange
        event = TONIGHT

        # Act
        what, problem = rows_d8.classify(event, {})
        on_the_wire = rows_d8.clear_send_allowed(event["type"], event["content"])

        # Assert
        self.assertIsNone(problem, what)
        self.assertTrue(on_the_wire)

    def test_a_reaction_with_a_body_is_clear_text(self) -> None:
        # Arrange
        event = variant(body="👍️")

        # Act
        what, problem = rows_d8.classify(event, {})
        on_the_wire = rows_d8.clear_send_allowed(event["type"], event["content"])

        # Assert
        self.assertIsNotNone(problem, what)
        self.assertFalse(on_the_wire)

    def test_a_reaction_with_more_in_its_relation_is_clear_text(self) -> None:
        # Arrange
        event = copy.deepcopy(TONIGHT)
        event["content"]["m.relates_to"]["is_falling_back"] = True

        # Act
        what, problem = rows_d8.classify(event, {})
        on_the_wire = rows_d8.clear_send_allowed(event["type"], event["content"])

        # Assert
        self.assertIsNotNone(problem, what)
        self.assertFalse(on_the_wire)

    def test_a_clear_message_is_clear_text(self) -> None:
        # Arrange
        event = {"event_id": "$clear-message", "type": "m.room.message", "sender": "@alice:localhost",
                 "content": {"msgtype": "m.text", "body": "plain words"}}

        # Act
        what, problem = rows_d8.classify(event, {})
        on_the_wire = rows_d8.clear_send_allowed(event["type"], event["content"])

        # Assert
        self.assertIsNotNone(problem, what)
        self.assertFalse(on_the_wire)


if __name__ == "__main__":
    unittest.main()
