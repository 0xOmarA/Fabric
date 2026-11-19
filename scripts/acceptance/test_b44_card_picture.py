"""B44 judges a profile card's picture (the owner's R15): the photo in the first read that finds the card's picture
passes and a generated picture first fails; no request for the picture on a second opening passes and one fails.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b44_card_picture.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b44 as b44  # noqa: E402

PHOTO = {"source": "ProfileBodyView", "kind": "photo", "owner": ""}
GENERATED = {"source": "ProfileBodyView", "kind": "generated", "owner": "@bob:localhost"}


class FirstReadTests(unittest.TestCase):
    def test_the_photo_first_passes(self) -> None:
        self.assertEqual(b44.judge_first([(0.05, None), (0.1, PHOTO)], "bob"), [])

    def test_a_generated_picture_first_or_none_fails(self) -> None:
        self.assertIn("first drew a generated picture", b44.judge_first([(0.1, GENERATED), (2.1, PHOTO)], "bob")[0])
        self.assertIn("never showed a picture", b44.judge_first([(0.1, None)], "bob")[0])

    def test_the_card_picture_is_the_profile_bodys(self) -> None:
        self.assertEqual(b44.card_picture([{"source": "AvatarView", "kind": "photo"}, PHOTO]), PHOTO)


class SecondOpeningTests(unittest.TestCase):
    def test_no_request_for_the_picture_passes_and_one_fails(self) -> None:
        asked = ["GET /_matrix/client/v3/sync?since=x", "GET /_matrix/client/v1/media/thumbnail/localhost/carolpic?width=96"]
        self.assertEqual(b44.judge_second(asked, "localhost/bobpic", "bob"), [])
        asked.append("GET /_matrix/client/v1/media/thumbnail/localhost/bobpic?width=240")
        self.assertIn("asked the server for the picture again", b44.judge_second(asked, "localhost/bobpic", "bob")[0])


if __name__ == "__main__":
    unittest.main()
