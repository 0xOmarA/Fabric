"""Rows C2 and C7 read a picture's timeline row and Fabric's picture viewer from the window's tree (`rows_c2`).

On 2026-11-17 C7 found no row for a 2,042,209-byte encrypted picture with no thumbnail: the row read "…, Photo, not
loaded, 2 MB" with Load (images-load-or-say-why), which `media_rows` did not take as a picture row; and C2 waited for a
Quick Look window while the picture showed in Fabric's own viewer inside the window (image-viewer). Stand-in trees taken
from those runs' evidence.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_c2_media.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_c2  # noqa: E402


def node(path: str, role: str, description: str = "", frame: Any = None) -> Dict[str, Any]:
    return {"path": path, "role": role, "title": "", "description": description, "value": "", "actions": [],
            "frame": frame or [0, 0, 10, 10]}


class Tree:
    """An app whose tree read answers `nodes`."""

    def __init__(self, nodes: List[Dict[str, Any]]) -> None:
        self.nodes = nodes

    def tree(self) -> List[Dict[str, Any]]:
        return self.nodes


class MediaStateTests(unittest.TestCase):
    def test_a_drawn_loading_and_not_loaded_picture_are_each_a_picture_row(self) -> None:
        self.assertEqual(rows_c2.media_state("bob 💕, 4:29 AM, Photo", "Photo"), "shown")
        self.assertEqual(rows_c2.media_state("bob 💕, 4:29 AM, Photo, loading", "Photo"), "loading")
        self.assertEqual(rows_c2.media_state("bob 💕, 4:29 AM, Photo, not loaded, 2 MB", "Photo"), "not loaded")
        self.assertEqual(rows_c2.media_state("bob, 4:29 AM, Photo, not loaded, 512 KB", "Photo"), "not loaded")

    def test_other_rows_and_other_words_are_not(self) -> None:
        self.assertIsNone(rows_c2.media_state("bob, 4:29 AM, Video", "Photo"))
        self.assertIsNone(rows_c2.media_state("bob, 4:29 AM, Photo, not loaded, soon", "Photo"))
        self.assertIsNone(rows_c2.media_state("bob, 4:29 AM, see the Photo", "Photo"))

    def test_media_rows_lists_the_senders_not_loaded_picture(self) -> None:
        app = Tree([node("w0/1/6/0/3/0/0", "AXCell", "⁨bob 💕⁩, 4:29 AM, Photo, not loaded, 2 MB"),
                    node("w0/1/6/0/4/0/0", "AXCell", "carol, 4:29 AM, Photo"),
                    node("w0/1/3/0/1/0/0", "AXCell", "Pictures 1a2b, bob: Photo")])
        self.assertEqual([n["path"] for n in rows_c2.media_rows(app, "bob", "Photo")], ["w0/1/6/0/3/0/0"])


class ViewerTests(unittest.TestCase):
    NAME = "c2-picture-0d5272.png"

    def viewer(self, picture_frame: Any = None) -> List[Dict[str, Any]]:
        return [node("w0", "AXWindow"),
                node("w0/1/6", "AXGroup", "Messages"),
                node("w0/9", "AXGroup", self.NAME + ", image viewer"),
                node("w0/9/0", "AXImage", self.NAME + ", fitted", picture_frame or [300, 200, 640, 480]),
                node("w0/9/1", "AXButton", "Close"),
                node("w0/2", "AXButton", "Close")]

    def test_the_viewer_its_picture_and_its_own_close_are_found(self) -> None:
        found = rows_c2.viewer_parts(Tree(self.viewer()), self.NAME)
        assert found is not None
        self.assertEqual(found["group"]["path"], "w0/9")
        self.assertEqual(found["picture"]["path"], "w0/9/0")
        self.assertEqual(found["close"]["path"], "w0/9/1")

    def test_a_picture_with_no_size_is_not_shown(self) -> None:
        found = rows_c2.viewer_parts(Tree(self.viewer([300, 200, 0, 0])), self.NAME)
        assert found is not None
        self.assertIsNone(found["picture"])

    def test_no_viewer_of_another_file(self) -> None:
        self.assertIsNone(rows_c2.viewer_parts(Tree(self.viewer()), "other.png"))


if __name__ == "__main__":
    unittest.main()
