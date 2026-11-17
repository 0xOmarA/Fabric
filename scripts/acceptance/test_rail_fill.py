"""How row K13 tells the rail's chosen fill from the hover fill and from none (rows_owner_1116.py).

Run: cd scripts/acceptance && /usr/bin/python3 -m unittest test_rail_fill
"""

from __future__ import annotations

import unittest

import rows_owner_1116 as rows


class RailFillTests(unittest.TestCase):
    def test_the_chosen_fill_in_every_appearance_is_chosen(self) -> None:
        for alpha in (0.24, 0.22, 0.32, 0.26):
            self.assertTrue(rows.is_selected_fill([1, 1, 1, alpha]), alpha)

    def test_a_hover_fill_a_clear_one_and_none_are_not(self) -> None:
        for alpha in (0.14, 0.12, 0.2, 0.18, 0):
            self.assertFalse(rows.is_selected_fill([1, 1, 1, alpha]), alpha)
        self.assertFalse(rows.is_selected_fill(None))
        self.assertFalse(rows.is_selected_fill([0, 0, 0, 0.22]))


class WaitSeenTests(unittest.TestCase):
    def test_a_failed_wait_names_the_senders_cells_and_keeps_the_tree(self) -> None:
        import tempfile
        from pathlib import Path

        class FakeRow:
            def __init__(self, folder: Path) -> None:
                self.folder = folder

            def wait(self, what, predicate, timeout, interval=0.25):
                raise rows.Fail(f"{what} did not happen within {timeout:.0f} s")

        class FakeApp:
            def tree(self):
                return [{"path": "w0/1", "role": "AXCell", "description": "bob, 07:01, Photo, not loaded, 2 MB"},
                        {"path": "w0/2", "role": "AXCell", "description": "alice, 07:00, hello"}]

        with tempfile.TemporaryDirectory() as folder:
            with self.assertRaises(rows.Fail) as caught:
                rows.wait_seen(FakeRow(Path(folder)), FakeApp(), "the row of a picture", lambda: None, 60, sender="bob")
            kept = list(Path(folder).glob("tree-*.jsonl"))
            self.assertEqual(len(kept), 1)
            self.assertEqual(len(kept[0].read_text().splitlines()), 2)
        self.assertIn("bob, 07:01, Photo, not loaded, 2 MB", str(caught.exception))
        self.assertNotIn("alice, 07:00", str(caught.exception))


if __name__ == "__main__":
    unittest.main()
