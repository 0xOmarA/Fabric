"""Rows C2 and C7 read a picture's timeline row and Fabric's picture viewer from the window's tree (`rows_c2`).

On 2026-11-17 C7 found no row for a 2,042,209-byte encrypted picture with no thumbnail: the row read "…, Photo, not
loaded, 2 MB" with Load (images-load-or-say-why), which `media_rows` did not take as a picture row; and C2 waited for a
Quick Look window while the picture showed in Fabric's own viewer inside the window (image-viewer). Stand-in trees taken
from those runs' evidence. At 07:23 C7 found no picture row from an unverified sender either: the label goes on after
", Photo" with the shield's sentence (and "edited", who reacted); a row is now found by its text up to the kind.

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
        self.assertEqual(rows_c2.media_state("bob 💕, 4:29 AM, Photo", "Photo", drawn=True), "drawn")
        self.assertEqual(rows_c2.media_state("bob 💕, 4:29 AM, Photo, loading", "Photo"), "loading")
        self.assertEqual(rows_c2.media_state("bob 💕, 4:29 AM, Photo, not loaded, 2 MB", "Photo"), "not loaded")
        self.assertEqual(rows_c2.media_state("bob, 4:29 AM, Photo, not loaded, 512 KB", "Photo"), "not loaded")

    def test_other_rows_and_other_words_are_not(self) -> None:
        self.assertIsNone(rows_c2.media_state("bob, 4:29 AM, Video", "Photo"))
        self.assertIsNone(rows_c2.media_state("bob, 4:29 AM, see the Photo", "Photo"))
        self.assertIsNone(rows_c2.media_state("bob, 4:29 AM, carol, Photo", "Photo"))
        self.assertIsNone(rows_c2.media_state("carol, 4:29 AM, Photo", "Photo", sender="bob"))
        # Words after the kind that name no state leave the picture as shown, never as not loaded.
        self.assertEqual(rows_c2.media_state("bob, 4:29 AM, Photo, not loaded, soon", "Photo"), "shown")


class RealLabelTests(unittest.TestCase):
    """Picture rows as the app speaks them (TimelineRowDescription and TimelineRowView, Localization/en.strings): the
    kind is followed by the shield's sentence, "edited" and who reacted, and the picture's state comes last. C7 of
    2026-11-17 07:23 read the first of these and found no picture row, because the label did not END with ", Photo"."""

    SHIELD = "\u2068bob 💕\u2069 doesn't use verification, so Fabric can't confirm this message came from them."
    UNVERIFIED = "\u2068bob 💕\u2069, 7:23 AM, Photo, " + SHIELD
    EDITED = "bob 💕, 7:23 AM, Photo, edited, \u2068alice\u2069 reacted with Red Heart; 3 people reacted with Thumbs Up"
    LOAD = "bob 💕, 7:23 AM, Photo, " + SHIELD + ", not loaded, 2 MB"
    FAILED = "bob 💕, 7:23 AM, Photo, edited, The picture isn’t available on the server."

    def rows(self, label: str, drawn: bool = False) -> List[Dict[str, Any]]:
        nodes = [node("w0/1/6/0/2/0/0", "AXCell", "bob 💕, 7:20 AM, hello"),
                 node("w0/1/6/0/3/0/0", "AXCell", label)]
        if drawn:
            nodes.append(node("w0/1/6/0/3/0/0/1", "AXImage", "picture.png", [40, 80, 360, 270]))
        return rows_c2.media_rows(Tree(nodes), "bob", "Photo")

    def test_an_unverified_senders_drawn_picture(self) -> None:
        found = self.rows(self.UNVERIFIED, drawn=True)
        self.assertEqual([(n["path"], n["media_state"]) for n in found], [("w0/1/6/0/3/0/0", "drawn")])

    def test_an_unverified_senders_picture_before_its_image_is_listed(self) -> None:
        self.assertEqual([n["media_state"] for n in self.rows(self.UNVERIFIED)], ["shown"])
        self.assertEqual([n["media_state"] for n in self.rows(self.UNVERIFIED + ", loading")], ["loading"])

    def test_an_edited_picture_with_reactions(self) -> None:
        self.assertEqual([n["media_state"] for n in self.rows(self.EDITED, drawn=True)], ["drawn"])
        self.assertEqual([n["media_state"] for n in self.rows(self.EDITED + ", loading")], ["loading"])

    def test_a_picture_waiting_for_load(self) -> None:
        self.assertEqual([n["media_state"] for n in self.rows(self.LOAD)], ["not loaded"])

    def test_a_failed_picture_says_its_sentence(self) -> None:
        found = self.rows(self.FAILED)
        self.assertEqual([(n["media_state"], n["media_failure"]) for n in found],
                         [("failed", "The picture isn’t available on the server.")])

    def test_an_image_child_without_a_size_is_not_drawn(self) -> None:
        nodes = [node("w0/5", "AXCell", self.UNVERIFIED + ", loading"), node("w0/5/1", "AXImage", "p.png", [0, 0, 0, 0])]
        self.assertEqual([n["media_state"] for n in rows_c2.media_rows(Tree(nodes), "bob", "Photo")], ["loading"])

    def test_the_words_are_the_apps(self) -> None:
        words = rows_c2.app_strings()
        self.assertEqual(rows_c2.LOADING, ", " + words["a11yPictureLoading"])
        self.assertIn("The picture isn’t available on the server.", rows_c2.FAILURES)
        self.assertEqual(len(rows_c2.FAILURES), 9)
        self.assertEqual(words["a11yAuthenticityIdentityless"].replace("%1$@", "\u2068bob 💕\u2069"), self.SHIELD)


class C2VRowTests(unittest.TestCase):
    """C2V at 07:36 on 2026-11-17 read AppKit's empty table cell as the picture's row ("offers no Open action (none)")
    and looked for a sticker's body that its row never speaks."""

    TREE = [node("w0/1/6/0/3", "AXRow"),
            node("w0/1/6/0/3/0", "AXCell"),
            node("w0/1/6/0/3/0/0", "AXCell", "\u2068bob\u2069, 7:36 AM, Photo"),
            node("w0/1/6/0/3/0/0/1", "AXImage", "c2v-b-1f3480.png", [40, 80, 360, 270]),
            node("w0/1/6/0/4/0", "AXCell"),
            node("w0/1/6/0/4/0/0", "AXCell", "\u2068bob\u2069, 7:36 AM, Sticker"),
            node("w0/1/6/0/4/0/0/1", "AXImage", "wave 1f3480", [40, 80, 160, 160])]

    def test_a_pictures_row_is_the_message_cell_inside_appkits_cell(self) -> None:
        row = rows_c2.picture_row(self.TREE, "c2v-b-1f3480.png")
        self.assertEqual(row and row["path"], "w0/1/6/0/3/0/0")
        self.assertIsNone(rows_c2.picture_row(self.TREE, "c2v-c-1f3480.png"))

    def test_the_stops_from_the_row_to_the_message_are_listed(self) -> None:
        listed = rows_c2.stops(self.TREE, "w0/1/6/0/3/0/0")
        self.assertEqual([part.split(" ")[0] for part in listed], ["AXRow", "AXCell", "AXCell"])
        self.assertIn("“” (0 actions, 1 children)", listed[1])

    def test_a_stickers_row_is_found_by_its_kind(self) -> None:
        found = rows_c2.media_rows(Tree(self.TREE), "bob", rows_c2.STICKER)
        self.assertEqual([(n["path"], n["media_state"]) for n in found], [("w0/1/6/0/4/0/0", "drawn")])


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
