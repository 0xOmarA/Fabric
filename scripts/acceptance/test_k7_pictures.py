"""Row K7 reads its pictures from the copy's own drawing (`axdrive picture`), never from the screen, and its picture
checks still fail when the app draws the wrong appearance or the wrong direction.

The picture used to be `screencapture -l` of the window, which needed the window on a display and Screen Recording, so
K7 never ran in a gate (nothing may come to the front on this Mac). The copy now draws its own window into a BMP inside
its data root, in the appearance and layout direction its own launch arguments gave it. These tests hold that:
- no function of the row names `screencapture`, and the runner has no `--pictures` option left;
- `capture` reads the picture the in-app step answered, and the step refuses a picture outside the socket's folder;
- with deliberate mistakes in made-up pictures (light drawn in a dark launch, dark in a light one, a left-to-right
  drawing in a right-to-left launch, the window's buttons left to right in a right-to-left launch, a room list no
  darker in dark), each check fails, and each passes on the right picture.

Nothing is launched, captured or read from any window; the pictures are BMP files written into a temporary folder.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_k7_pictures.py
"""

from __future__ import annotations

import ast
import json
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402
import rows_k7  # noqa: E402
import run  # noqa: E402

HERE = Path(__file__).resolve().parent
Colour = Tuple[int, int, int]

# A made-up window of 400 x 300 points at scale 1: a room list and a timeline below a 40 pt toolbar, two message rows.
WIDTH, HEIGHT = 400, 300
LIGHT_TIMELINE, DARK_TIMELINE = (245, 245, 245), (24, 24, 26)
LIGHT_ROOMS, DARK_ROOMS = (210, 200, 215), (16, 12, 18)
LIGHT_INK, DARK_INK = (20, 20, 20), (235, 235, 235)


class Row:
    """The row as K7's checks use it: `check` fails with the evidence, notes are kept."""

    def __init__(self) -> None:
        self.notes: List[str] = []
        self.folder = Path(tempfile.mkdtemp(prefix="k7-test-"))

    def note(self, text: str) -> None:
        self.notes.append(text)

    def check(self, condition: bool, evidence: str) -> None:
        if not condition:
            raise kit.Fail(evidence)
        self.note(evidence)


def layout(right_to_left: bool) -> Dict[str, Tuple[float, float, float, float]]:
    """Window frames (points, top left) of the parts, mirrored for right to left."""
    rooms, timeline = (0.0, 40.0, 100.0, 260.0), (100.0, 40.0, 300.0, 260.0)
    ltr_row, rtl_row = (100.0, 60.0, 300.0, 50.0), (100.0, 130.0, 300.0, 50.0)
    close, minimise, full = (8.0, 8.0, 14.0, 14.0), (28.0, 8.0, 14.0, 14.0), (48.0, 8.0, 14.0, 14.0)
    parts = {"rooms": rooms, "timeline": timeline, "ltr row": ltr_row, "rtl row": rtl_row, "close": close,
             "minimise": minimise, "full": full}
    if right_to_left:
        parts = {k: (WIDTH - f[0] - f[2], f[1], f[2], f[3]) for k, f in parts.items()}
    return parts


def tree(right_to_left: bool) -> List[Dict[str, Any]]:
    """The window's Accessibility tree as the driver answers it, laid out `right_to_left` or not."""
    p = layout(right_to_left)
    return [
        {"path": "w0", "role": "AXWindow", "frame": [0, 0, WIDTH, HEIGHT], "title": "Fabric"},
        {"path": "w0/0", "role": "AXButton", "subrole": "AXCloseButton", "frame": list(p["close"])},
        {"path": "w0/1", "role": "AXButton", "subrole": "AXMinimizeButton", "frame": list(p["minimise"])},
        {"path": "w0/2", "role": "AXButton", "subrole": "AXFullScreenButton", "frame": list(p["full"])},
        {"path": "w0/3", "role": "AXTable", "description": "Rooms", "frame": list(p["rooms"])},
        {"path": "w0/4", "role": "AXTable", "description": "Messages", "frame": list(p["timeline"])},
        {"path": "w0/4/0", "role": "AXCell", "description": f"bob, {rows_k7.LTR_TEXT}", "frame": list(p["ltr row"])},
        {"path": "w0/4/1", "role": "AXCell", "description": f"bob, {rows_k7.RTL_TEXT}", "frame": list(p["rtl row"])},
    ]


def picture(folder: Path, name: str, dark: bool, right_to_left: bool, rooms_dark: Optional[bool] = None) -> Path:
    """A BMP of the window as the copy writes it (32-bit, top-down, blue-green-red-alpha): the room list and the
    timeline in `dark` or light, the avatar on the leading side of the first row, each message's text on its own
    side of the text column, the rows laid out `right_to_left` or not. `rooms_dark` overrides the room list's look."""
    p = layout(right_to_left)
    timeline, ink = (DARK_TIMELINE, DARK_INK) if dark else (LIGHT_TIMELINE, LIGHT_INK)
    rooms = DARK_ROOMS if (dark if rooms_dark is None else rooms_dark) else LIGHT_ROOMS
    pixels = [[timeline for _ in range(WIDTH)] for _ in range(HEIGHT)]

    def fill(frame: Tuple[float, float, float, float], colour: Colour) -> None:
        for y in range(int(frame[1]), int(frame[1] + frame[3])):
            for x in range(int(frame[0]), int(frame[0] + frame[2])):
                pixels[y][x] = colour

    fill(p["rooms"], rooms)
    first = p["ltr row"]
    gutter = rows_k7.GUTTER
    avatar_x = first[0] + first[2] - 20 - 36 if right_to_left else first[0] + 20
    fill((avatar_x, first[1] + 6, 36, 36), (200, 90, 40))
    for row, own_rtl in ((p["ltr row"], False), (p["rtl row"], True)):
        # Each text 60 pt wide on its own side of the text column (the row without its leading gutter), and clear of
        # the row's trailing edge by a gutter's width, where the avatar check reads.
        if right_to_left:
            text_x = row[0] + row[2] - gutter - 8 - 60 if own_rtl else row[0] + gutter + 6
        else:
            text_x = row[0] + row[2] - gutter - 6 - 60 if own_rtl else row[0] + gutter + 8
        fill((text_x, row[1] + 24, 60, 12), ink)
    data = bytearray()
    for line in pixels:
        for r, g, b in line:
            data += bytes((b, g, r, 255))
    header = b"BM" + struct.pack("<IHHI", 54 + len(data), 0, 0, 54)
    header += struct.pack("<IiiHHIIiiII", 40, WIDTH, -HEIGHT, 1, 32, 0, len(data), 2835, 2835, 0, 0)
    path = folder / f"{name}.bmp"
    path.write_bytes(header + bytes(data))
    return path


def look(mode: str, dark: bool, drawn_right_to_left: bool, rooms_dark: Optional[bool] = None) -> rows_k7.Look:
    """The launch `mode` (right to left for "right-to-left") with a picture drawn `dark` and `drawn_right_to_left`."""
    right_to_left = mode == "right-to-left"
    found = rows_k7.Look(mode, tree(right_to_left), right_to_left)
    found.picture = rows_k7.Picture(picture(Path(tempfile.mkdtemp(prefix="k7-picture-")), mode, dark, drawn_right_to_left,
                                            rooms_dark), found.window)
    return found


class TheRowNeverReadsTheScreen(unittest.TestCase):
    def test_no_function_of_the_row_names_screencapture(self) -> None:
        # Arrange
        source = (HERE / "rows_k7.py").read_text()

        # Act
        tree_ = ast.parse(source)
        naming = sorted(node.name for node in ast.walk(tree_) if isinstance(node, ast.FunctionDef)
                        and any(isinstance(inner, ast.Constant) and isinstance(inner.value, str)
                                and "screencapture" in inner.value and "/" in inner.value for inner in ast.walk(node)))

        # Assert
        self.assertEqual(naming, [])
        self.assertNotIn("pictures_wanted", source)

    def test_the_runner_has_no_pictures_option(self) -> None:
        # Act
        with mock.patch.object(sys, "stderr"), self.assertRaises(SystemExit) as refused:
            run.main(["--pictures", "--list"])

        # Assert
        self.assertEqual(refused.exception.code, 2)


class CaptureReadsTheCopysOwnDrawing(unittest.TestCase):
    def test_capture_reads_the_picture_the_in_app_step_answered(self) -> None:
        # Arrange
        t = Row()
        found = rows_k7.Look("dark", tree(False), False)
        drawn = picture(t.folder, "dark", dark=True, right_to_left=False)
        app = mock.Mock()
        app.in_app_picture.return_value = {"path": str(drawn), "appearance": "NSAppearanceNameDarkAqua", "direction": "left-to-right"}

        # Act
        with mock.patch.object(rows_k7, "PICTURES", t.folder / "kept"), \
                mock.patch.object(kit, "run", return_value=subprocess.CompletedProcess([], 0, "", "")):
            taken = rows_k7.capture(t, app, found)  # type: ignore[arg-type]

        # Assert
        app.in_app_picture.assert_called_once_with("dark", "the dark window")
        self.assertEqual((taken.width, taken.height, taken.scale), (WIDTH, HEIGHT, 1.0))
        self.assertIn("NSAppearanceNameDarkAqua", taken.note)

    def test_the_in_app_step_refuses_a_picture_outside_the_sockets_folder(self) -> None:
        # Arrange
        folder = Path(tempfile.mkdtemp(prefix="k7-driver-"))
        elsewhere = Path(tempfile.mkdtemp(prefix="k7-elsewhere-")) / "dark.bmp"
        elsewhere.write_bytes(b"BM")
        app = kit.App.__new__(kit.App)
        app.socket = folder / "socket"
        answer = subprocess.CompletedProcess([], 0, json.dumps({"path": str(elsewhere)}) + "\n", "")

        # Act
        with mock.patch.object(kit.App, "in_app_step", return_value=answer), self.assertRaises(kit.Fail) as refused:
            app.in_app_picture("dark", "the dark window")

        # Assert
        self.assertIn("not", str(refused.exception))


class ThePictureChecksFailOnTheWrongDrawing(unittest.TestCase):
    def test_a_dark_launch_drawn_dark_passes_and_drawn_light_fails(self) -> None:
        # Arrange
        right, mistake = look("dark", dark=True, drawn_right_to_left=False), look("dark", dark=False, drawn_right_to_left=False)

        # Act
        rows_k7.check_appearance(Row(), right)  # type: ignore[arg-type]
        with self.assertRaises(kit.Fail) as failed:
            rows_k7.check_appearance(Row(), mistake)  # type: ignore[arg-type]

        # Assert
        self.assertIn("dark", str(failed.exception))

    def test_a_light_launch_drawn_dark_fails(self) -> None:
        # Arrange
        right, mistake = look("light", dark=False, drawn_right_to_left=False), look("light", dark=True, drawn_right_to_left=False)

        # Act
        rows_k7.check_appearance(Row(), right)  # type: ignore[arg-type]
        with self.assertRaises(kit.Fail) as failed:
            rows_k7.check_appearance(Row(), mistake)  # type: ignore[arg-type]

        # Assert
        self.assertIn("light", str(failed.exception))

    def test_a_right_to_left_launch_drawn_left_to_right_fails(self) -> None:
        # Arrange
        right = look("right-to-left", dark=False, drawn_right_to_left=True)
        mistake = look("right-to-left", dark=False, drawn_right_to_left=False)

        # Act
        rows_k7.check_messages(Row(), right)  # type: ignore[arg-type]
        with self.assertRaises(kit.Fail) as failed:
            rows_k7.check_messages(Row(), mistake)  # type: ignore[arg-type]

        # Assert
        self.assertIn("right-to-left", str(failed.exception))

    def test_a_left_to_right_launch_drawn_right_to_left_fails(self) -> None:
        # Arrange
        right = look("light", dark=False, drawn_right_to_left=False)
        mistake = look("light", dark=False, drawn_right_to_left=True)

        # Act
        rows_k7.check_messages(Row(), right)  # type: ignore[arg-type]
        with self.assertRaises(kit.Fail):
            rows_k7.check_messages(Row(), mistake)  # type: ignore[arg-type]

    def test_window_buttons_left_to_right_in_a_right_to_left_launch_fail(self) -> None:
        # Arrange
        right = rows_k7.Look("right-to-left", tree(True), True)
        mistake = rows_k7.Look("right-to-left", tree(False), True)

        # Act
        rows_k7.check_direction(Row(), right)  # type: ignore[arg-type]
        with self.assertRaises(kit.Fail) as failed:
            rows_k7.check_direction(Row(), mistake)  # type: ignore[arg-type]

        # Assert
        self.assertIn("right to left", str(failed.exception))

    def test_a_room_list_no_darker_in_dark_fails(self) -> None:
        # Arrange
        looks = {"light": look("light", dark=False, drawn_right_to_left=False),
                 "dark": look("dark", dark=True, drawn_right_to_left=False, rooms_dark=False)}

        # Act
        with self.assertRaises(kit.Fail) as failed:
            rows_k7.check_colours(Row(), looks)  # type: ignore[arg-type]

        # Assert
        self.assertIn("room list is darker in dark", str(failed.exception))


if __name__ == "__main__":
    unittest.main()
