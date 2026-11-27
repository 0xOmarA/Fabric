"""K21 counts an empty band above the list pane's foot only when it stays: a band still there in every further read
fails, and a band from one read that lacked a line of the foot (the sync's share, rebuilt as it changes) does not.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_k21_band.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_k21 as k21  # noqa: E402

LIST = {"role": "AXScrollArea", "path": "w0/1/0/1", "frame": [72, 403, 260, 282]}
MORE = {"role": "AXGroup", "path": "w0/1/0/3", "title": "1 more…", "frame": [113, 719, 55, 16]}
SYNC = {"role": "AXGroup", "path": "w0/1/0/2", "title": "Syncing history 7%", "frame": [72, 685, 260, 28]}
WITHOUT_ITS_SYNC_LINE = [LIST, MORE]
WHOLE = [LIST, SYNC, MORE]


class Window:
    """A window whose reads come from a list, the last one for ever."""

    def __init__(self, reads: List[List[Dict[str, Any]]]) -> None:
        self.reads = reads
        self.asked = 0

    def tree(self) -> List[Dict[str, Any]]:
        self.asked += 1
        return self.reads[min(self.asked, len(self.reads)) - 1]


class BandTests(unittest.TestCase):
    def test_a_band_in_every_read_stays(self) -> None:
        window = Window([WITHOUT_ITS_SYNC_LINE])
        self.assertEqual(k21.band_that_stays(window, LIST["path"], 16, pause=0), 34)
        self.assertEqual(window.asked, 3)

    def test_a_band_gone_in_the_next_read_does_not_count(self) -> None:
        window = Window([WHOLE])
        self.assertIsNone(k21.band_that_stays(window, LIST["path"], 16, pause=0))
        self.assertEqual(window.asked, 1)

    def test_a_band_gone_only_in_the_third_read_does_not_count(self) -> None:
        window = Window([WITHOUT_ITS_SYNC_LINE, WITHOUT_ITS_SYNC_LINE, WHOLE])
        self.assertIsNone(k21.band_that_stays(window, LIST["path"], 16, pause=0))

    def test_a_list_or_foot_that_cannot_be_read_counts_as_the_band(self) -> None:
        self.assertEqual(k21.band_that_stays(Window([[MORE]]), LIST["path"], 16, pause=0), 17)
        self.assertEqual(k21.band_that_stays(Window([[LIST]]), LIST["path"], 16, pause=0), 17)

    def test_the_foot_without_its_sync_line_reads_one_line_too_low(self) -> None:
        self.assertEqual(k21.foot(WITHOUT_ITS_SYNC_LINE)[0], 719)  # type: ignore[index]
        self.assertEqual(k21.foot(WHOLE)[0], 685)  # type: ignore[index]


if __name__ == "__main__":
    unittest.main()
