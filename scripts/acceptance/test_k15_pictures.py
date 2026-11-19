"""K15 judges the pictures the copy draws (the owner's R17 and R6): one person's generated picture in one colour at
every place passes; another colour in one place, the direct conversation's monogram in his place or a place with no
picture of him fails; Settings drawing the account's photo passes and its generated picture fails.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_k15_pictures.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_k15 as k15  # noqa: E402

BOB = "@bob:localhost"
DM = "!dm:localhost"
TEAL = [0.169, 0.675, 0.463, 1.0]
PURPLE = [0.541, 0.18, 0.6, 1.0]


def picture(kind: str = "generated", owner: str = BOB, colour: List[float] = TEAL, **more: Any) -> Dict[str, Any]:
    return dict({"kind": kind, "owner": owner, "colour": colour, "source": "AvatarView", "table": "", "place": ""}, **more)


def everywhere(**changed: Dict[str, Any]) -> Dict[str, List[Dict[str, Any]]]:
    placed = {place: [picture()] for place in k15.PLACES}
    for place, p in changed.items():
        placed[place.replace("_", " ")] = [p]
    return placed


class PlaceTests(unittest.TestCase):
    def test_places_are_told_by_view_list_and_step(self) -> None:
        self.assertEqual(k15.place_of(picture(source="ProfileBodyView"), "profile"), "the profile card")
        self.assertEqual(k15.place_of(picture(table="Messages"), "conversation"), "the conversation")
        self.assertEqual(k15.place_of(picture(table="Conversations"), "conversation"), "the sidebar")
        self.assertEqual(k15.place_of(picture(source="ProfileBodyView"), "details"), "the details")

    def test_the_direct_conversations_picture_stands_for_bob(self) -> None:
        found = [picture(), picture(kind="monogram", owner=DM), picture(owner="@carol:localhost")]
        self.assertEqual(len(k15.of_person(found, BOB, DM)), 2)


class PersonTests(unittest.TestCase):
    def test_one_colour_everywhere_passes(self) -> None:
        self.assertEqual(k15.judge_person(everywhere(), BOB), [])

    def test_another_colour_in_the_sidebar_fails(self) -> None:
        problems = k15.judge_person(everywhere(**{"the sidebar": picture(colour=PURPLE)}), BOB)
        self.assertEqual(len(problems), 1)
        self.assertIn("more than one colour", problems[0])

    def test_the_monogram_in_his_place_fails(self) -> None:
        problems = k15.judge_person(everywhere(**{"the sidebar": picture(kind="monogram", owner=DM, colour=PURPLE)}), BOB)
        self.assertIn("draws monogram of !dm:localhost", problems[0])

    def test_a_place_without_his_picture_fails(self) -> None:
        placed = everywhere()
        del placed["the details"]
        self.assertIn("the details draws no picture", k15.judge_person(placed, BOB)[0])


class AccountRowTests(unittest.TestCase):
    def test_the_accounts_photo_passes_and_its_generated_picture_fails(self) -> None:
        alice = "@alice:localhost"
        self.assertEqual(k15.judge_account_row([picture(kind="photo", owner="")], alice), [])
        problems = k15.judge_account_row([picture(owner=alice)], alice)
        self.assertEqual(len(problems), 2)


if __name__ == "__main__":
    unittest.main()
