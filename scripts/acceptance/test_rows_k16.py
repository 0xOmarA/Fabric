"""How row K16 judges the space rail at rest (rows_k16.cut_tiles): a tile the region's top or bottom edge cuts fails; a
tile wholly inside or wholly scrolled out of view passes.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_k16.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_k16 as k16  # noqa: E402

REGION = (12.0, 100.0, 52.0, 416.0)  # eight pitches of 52 pt
# Tiles 36 pt on a 52 pt pitch, centred: at rest on a whole pitch each starts 8 pt into its pitch.
AT_REST = {f"s{i}": (20.0, 100.0 + 8 + 52 * (i - 2), 36.0, 36.0) for i in range(12)}


class CutTiles(unittest.TestCase):
    def test_a_rail_on_whole_pitches_cuts_nothing(self) -> None:
        self.assertEqual(k16.cut_tiles(AT_REST, REGION), [])

    def test_a_rail_off_a_whole_pitch_cuts_a_tile(self) -> None:
        # Moved 26 pt, half a pitch: the region's top edge cuts a tile.
        moved = {name: (b[0], b[1] - 26, b[2], b[3]) for name, b in AT_REST.items()}
        cut = k16.cut_tiles(moved, REGION)
        self.assertTrue(cut)
        self.assertIn("s2", cut)

    def test_tiles_wholly_out_of_view_are_not_cut(self) -> None:
        out = {"above": (20.0, 10.0, 36.0, 36.0), "below": (20.0, 600.0, 36.0, 36.0)}
        self.assertEqual(k16.cut_tiles(out, REGION), [])


if __name__ == "__main__":
    unittest.main()
