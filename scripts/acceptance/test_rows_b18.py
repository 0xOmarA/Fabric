"""Row B18's lookup of bob's location rows (OWNER rows, 2026-11-18): by their words, in the open conversation's table
"Messages" alone. The conversation list's cell of the room quotes the last message as its preview and comes first in
the window's tree; AppKit's empty cell around a message's cell holds no words. Nodes as the window gave them on
b390ae3425 (instance 59's kept tree).

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_rows_b18.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_b18_b22 as b18  # noqa: E402

TABLE = "w0/1/6/0"
NOWHERE = "bob 💕, 8:55 AM, Location: ⁨Nowhere 72f3e3⁩"


def window(preview: str) -> List[Dict[str, Any]]:
    return [
        {"path": "w0", "role": "AXWindow", "title": "Location room 1a2b", "description": ""},
        {"path": "w0/1/3/0/0", "role": "AXCell", "title": "", "description": f"Location room 1a2b, {preview}"},
        {"path": TABLE, "role": "AXTable", "title": "", "description": "Messages"},
        {"path": f"{TABLE}/2", "role": "AXRow", "title": "", "description": ""},
        {"path": f"{TABLE}/2/0", "role": "AXCell", "title": "", "description": ""},
        {"path": f"{TABLE}/2/0/0", "role": "AXCell", "title": "", "description": NOWHERE},
    ]


class LocationRowLookup(unittest.TestCase):
    def test_the_transcripts_cell_is_found_though_the_lists_preview_comes_first(self) -> None:
        found = b18.transcript_row(window("bob: Location: Nowhere 72f3e3"), TABLE, "Nowhere 72f3e3")
        self.assertEqual(found["path"], f"{TABLE}/2/0/0")
        self.assertEqual(found["description"], NOWHERE)

    def test_a_preview_alone_is_no_row_of_the_conversation(self) -> None:
        nodes = [n for n in window("bob: Location: Nowhere 72f3e3") if not n["path"].startswith(TABLE + "/2")]
        self.assertIsNone(b18.transcript_row(nodes, TABLE, "Nowhere 72f3e3"))

    def test_no_transcript_table_finds_nothing(self) -> None:
        self.assertIsNone(b18.transcript_row(window("bob: Nowhere 72f3e3"), None, "Nowhere 72f3e3"))


if __name__ == "__main__":
    unittest.main()
