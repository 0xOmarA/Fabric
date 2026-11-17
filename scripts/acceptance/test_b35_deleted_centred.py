"""B35 judges a removed message's sentence against its tile (the owner's R16), from the frames the in-app `rows` read
gives in the window: centred beside the tile passes; the sentence at the tile's top, over the tile, without a tile or
missing fails.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b35_deleted_centred.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b35 as b35  # noqa: E402

TILE = [276.0, 500.0, 36.0, 36.0]
ROW = {"view": "1", "frame": [260.0, 492.0, 700.0, 52.0],
       "lines": [{"text": b35.SENTENCE, "frame": [324.0, 509.0, 160.0, 18.0]}],
       "marks": [{"shape": "rounded(radius: 6.0, fill: …)", "frame": TILE}, {"shape": "symbol(trash, …)", "frame": TILE}]}


class JudgeTests(unittest.TestCase):
    def test_a_sentence_centred_beside_its_tile_passes(self) -> None:
        self.assertEqual(b35.judge("the conversation", b35.tombstone_parts(ROW)), [])

    def test_developments_sentence_at_the_tiles_top_fails(self) -> None:
        top = dict(ROW, lines=[{"text": b35.SENTENCE, "frame": [324.0, 518.0, 160.0, 18.0]}])
        problems = b35.judge("the conversation", b35.tombstone_parts(top))
        self.assertEqual(len(problems), 1)
        self.assertIn("+9.0 pt", problems[0])

    def test_a_sentence_over_its_tile_fails(self) -> None:
        over = dict(ROW, lines=[{"text": b35.SENTENCE, "frame": [280.0, 509.0, 160.0, 18.0]}])
        self.assertIn("over its tile", b35.judge("the thread card", b35.tombstone_parts(over))[0])

    def test_no_tile_or_no_tombstone_fails(self) -> None:
        bare = dict(ROW, marks=[])
        self.assertIn("no tile", b35.judge("the thread card", b35.tombstone_parts(bare))[0])
        other = dict(ROW, lines=[{"text": "hello", "frame": [324.0, 509.0, 40.0, 18.0]}])
        self.assertIsNone(b35.tombstone_parts(other))
        self.assertIn("shows no row", b35.judge("the thread card", None)[0])


if __name__ == "__main__":
    unittest.main()
