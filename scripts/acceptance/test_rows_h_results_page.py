"""How the search rows find the search results (rows_h.results_page, result_rows; search_rows.results_in,
message_cards): the results page of 2026-11-19 (develop a37558b8ca, read in the real window at 01:30) holds a "Results for:"
header, "Sorted by", a count, a kind chooser and one pressable cell a result, with no identifier; the card of before
is found by its identifier and lists its results as table rows. A window with neither has no results; the sidebar's
cell of the same room is never a result.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_h_results_page.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_h as h  # noqa: E402
import rows_h4_h5_h16 as h4  # noqa: E402
import search_rows  # noqa: E402

RESULT = "Probe a6e1, bob 💕, 1:30 AM, the launchplan1ab4 is ready"
# The tree read at 01:30 after the search was pressed (instance 153, row Z9's probe), trimmed to what the readers meet.
PAGE = [
    {"path": "w0/0/0/3", "role": "AXCell", "description": "Probe a6e1, bob: the launchplan1ab4 is ready"},
    {"path": "w0/1", "role": "AXSplitGroup", "description": ""},
    {"path": "w0/1/0", "role": "AXScrollArea", "description": ""},
    {"path": "w0/1/0/0", "role": "AXStaticText", "value": "Results for: ⁨launchplan1ab4⁩"},
    {"path": "w0/1/0/1", "role": "AXStaticText", "value": "Sorted by"},
    {"path": "w0/1/0/2", "role": "AXPopUpButton", "description": "Newest", "value": "Newest", "enabled": False},
    {"path": "w0/1/0/3", "role": "AXStaticText", "value": "1 result"},
    {"path": "w0/1/0/4", "role": "AXPopUpButton", "description": "Results", "value": "Messages"},
    {"path": "w0/1/0/5", "role": "AXCell", "description": RESULT},
    {"path": "w0/1/0/5/0", "role": "AXStaticText", "value": "Probe a6e1"},
    {"path": "w0/1/0/5/2", "role": "AXGroup", "identifier": "timeline.message", "description": "bob 💕, 1:30 AM, the launchplan1ab4 is ready"},
]
CARD = [
    {"path": "w0/2", "role": "AXTable", "identifier": h.RESULTS_LIST, "description": "Search results"},
    {"path": "w0/2/0", "role": "AXRow", "description": ""},
    {"path": "w0/2/0/0", "role": "AXCell", "description": RESULT},
    {"path": "w0/2/1", "role": "AXRow", "description": ""},
    {"path": "w0/2/1/0", "role": "AXStaticText", "value": "Messages"},
]


class ResultsPage(unittest.TestCase):
    def test_the_page_is_found_by_its_header_and_lists_its_result_cells(self) -> None:
        page = h.results_page(PAGE)
        self.assertEqual(page["path"], "w0/1/0")
        self.assertEqual([r["description"] for r in h.result_rows(PAGE, page)], [RESULT])

    def test_the_card_of_before_is_still_read(self) -> None:
        page = h.results_page(CARD)
        self.assertEqual(page["path"], "w0/2")
        self.assertEqual([r["description"] for r in h.result_rows(CARD, page)], [RESULT])

    def test_no_page_and_no_card_is_no_results(self) -> None:
        self.assertIsNone(h.results_page([n for n in PAGE if not n.get("value", "").startswith("Results for:")]))

    def test_the_search_rows_read_the_pages_message_cards_never_the_sidebars(self) -> None:
        self.assertEqual(search_rows.message_cards(PAGE, ["launchplan1ab4"]), ["launchplan1ab4"])
        self.assertEqual(search_rows.results_in(PAGE)["path"], "w0/1/0")
        sidebar_only = [PAGE[0]]
        self.assertEqual(search_rows.message_cards(sidebar_only, ["launchplan1ab4"]), [])


class TimelineDrawnCards(unittest.TestCase):
    def test_a_card_holding_the_timelines_message_is_drawn_by_it_and_the_card_of_before_is_not(self) -> None:
        self.assertTrue(h4.drawn_by_the_timeline(PAGE, PAGE[8]))
        self.assertFalse(h4.drawn_by_the_timeline(CARD, CARD[1]))


if __name__ == "__main__":
    unittest.main()
