"""How row K17 judges a profile's opening (rows_k17.judge_card): a profile whose picture is the photo at every tick
passes; one that draws the generated picture or the neutral tile at any tick fails, its first frame named; no tick
reading it fails; a tick without pictures (a driver that does not read them) is a failure of the read; the card's part
reads only the pictures its predicate takes (the card's window), never the transcript's photo beside it.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_k17.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402
import rows_k17 as k17  # noqa: E402

BOB = "@bob:example.org"
AVATAR = {"source": "AvatarView", "kind": "photo", "owner": "", "table": "Messages"}


def ticks(*cards: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """One tick per entry: the transcript's avatar, and the card's pictures given."""
    return [{"tick": n, "at": n / 60, "rows": [], "pictures": [AVATAR] + [dict(p, source=k17.CARD) for p in card]}
            for n, card in enumerate(cards)]


PHOTO = {"kind": "photo", "owner": ""}
GENERATED = {"kind": "generated", "owner": BOB}
NOT_KNOWN = {"kind": "not-known", "owner": ""}


class JudgeCard(unittest.TestCase):
    def test_the_photo_from_the_first_tick_passes(self) -> None:
        problems, summary = k17.judge_card(ticks([], [], [PHOTO], [PHOTO], [PHOTO]))
        self.assertEqual(problems, [])
        self.assertIn("photo from tick 2", summary)

    def test_a_generated_first_frame_fails_and_is_named(self) -> None:
        problems, summary = k17.judge_card(ticks([], [GENERATED], [PHOTO], [PHOTO]))
        self.assertEqual(len(problems), 1)
        self.assertIn("tick 1", problems[0])
        self.assertIn(f"generated of {BOB}", problems[0])
        self.assertIn("its first frame", problems[0])
        self.assertIn("generated from tick 1", summary)
        self.assertIn("photo from tick 2", summary)

    def test_the_neutral_tile_after_the_photo_fails(self) -> None:
        problems, _ = k17.judge_card(ticks([PHOTO], [NOT_KNOWN], [PHOTO]))
        self.assertEqual(len(problems), 1)
        self.assertIn("not-known", problems[0])
        self.assertNotIn("its first frame", problems[0])

    def test_no_tick_reading_the_card_fails(self) -> None:
        problems, summary = k17.judge_card(ticks([], [], []))
        self.assertEqual(len(problems), 1)
        self.assertIn("no tick of 3", problems[0])
        self.assertIn("never read", summary)

    def test_a_tick_without_pictures_is_a_failed_read(self) -> None:
        with self.assertRaises(kit.Fail):
            k17.judge_card([{"tick": 0, "at": 0.0, "rows": []}])


class CardPart(unittest.TestCase):
    def test_only_the_cards_window_is_read(self) -> None:
        def on_the_card(p: Dict[str, Any]) -> bool:
            return p.get("source") == "AvatarView" and p.get("window") == 2

        card = {"source": "AvatarView", "window": 2}
        ticks = [{"tick": 0, "at": 0.0, "pictures": [dict(AVATAR, window=1)]},
                 {"tick": 1, "at": 0.02, "pictures": [dict(AVATAR, window=1), dict(card, **GENERATED)]},
                 {"tick": 2, "at": 0.03, "pictures": [dict(AVATAR, window=1), dict(card, **PHOTO)]}]
        problems, summary = k17.judge_card(ticks, on_the_card, "the profile card")
        self.assertEqual(len(problems), 1)
        self.assertIn("tick 1", problems[0])
        self.assertIn("the profile card draws generated", problems[0])
        self.assertIn("the profile card's picture: generated from tick 1", summary)


if __name__ == "__main__":
    unittest.main()
