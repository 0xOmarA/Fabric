"""K7. Light, dark and right-to-left, each selected for the row's own process only.

AppKit reads `-Key value` launch arguments as the process's own defaults (the argument domain), so the row launches
the real bundle three times on one data root, with the appearance and the language direction given that way. On a Mac
set to dark, `-AppleInterfaceStyle Light` still draws dark; `-NSRequiresAquaSystemAppearance YES` draws light (seen
in the pictures, 2026-11-13). The Mac's own appearance and languages are never written; the row reads them before and
after and checks they did not change.

Each launch is checked from outside the app:
- Accessibility frames: AppKit's own window buttons (close, minimise, full screen) show the layout direction AppKit
  gave the process; the rail, the room list, the timeline, the conversation header, the composer and the search field
  take the mirrored frames of the left-to-right window, so the room list moves to the right of the conversation; no
  element lies outside its parent and no two siblings overlap.
- The window's own picture, by its window number (`screencapture -l`, never the screen), only in a run started with
  `--pictures` and only when this Mac already allows capture: macOS can still ask the person at the Mac to confirm
  Screen Recording although the grant reads yes (03:21 on 2026-11-13), so no ordinary, rerun or recorded run takes
  one, and without `--pictures` the row reports this part as not run: each message's text sits by its own direction (an Arabic
  message on the right, an English one on the left, in both layouts), the avatar sits on the layout's leading side,
  the timeline is light in light and dark in dark, and text meets a contrast floor against its own background. The
  pictures are kept for a person's eye. Message rows expose no children through Accessibility (no link, no avatar
  button), so where their text sits can only be read from the picture.
- The unified log: whether the app says which appearance and direction it runs in.
"""

from __future__ import annotations

import json
import secrets
import shutil
import statistics
import struct
import subprocess
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row

# The tests channel every test copy is compiled as, whose identifier is its log subsystem.
SUBSYSTEM = kit.SUBSYSTEM
LIGHT = ["-NSRequiresAquaSystemAppearance", "YES"]
DARK = ["-AppleInterfaceStyle", "Dark"]
RIGHT_TO_LEFT = LIGHT + ["-AppleLanguages", "(ar)", "-AppleTextDirection", "YES",
                         "-NSForceRightToLeftWritingDirection", "YES"]
MODES = (("light", LIGHT), ("dark", DARK), ("right-to-left", RIGHT_TO_LEFT))
ROOM = "Directions"
LTR_TEXT = "Docs first, then the rest of the plan for the week"
RTL_TEXT = "رابط أولاً ثم بقية خطة الأسبوع كلها"
PICTURES = kit.WORK / "k7"
# Text must stand out from its own background by at least this ratio (WCAG's floor for body text is 4.5). Anti-aliased
# glyph edges never reach the text's colour, so an element's ink is measured at the 80th percentile of its ink pixels'
# ratios: per element, the strongest fifth of its ink, so a faint word beside strong ones in the same row is not caught.
CONTRAST_FLOOR = 4.5
SLACK = 1.5  # points of rounding tolerated between frames
GUTTER = 64  # points on a message row's leading side that hold the avatar (DESIGN.md: 20 pt inset, 36 pt avatar)
INK = 40  # a pixel is ink when one of its channels differs from the background by more than this

Frame = Tuple[float, float, float, float]


# MARK: Frames


def frame_of(node: Dict[str, Any]) -> Optional[Frame]:
    value = node.get("frame")
    if not value or value[2] <= 0 or value[3] <= 0:
        return None
    return (value[0], value[1], value[2], value[3])


def centre_x(frame: Frame) -> float:
    return frame[0] + frame[2] / 2


def inside(inner: Frame, outer: Frame) -> bool:
    return (inner[0] >= outer[0] - SLACK and inner[1] >= outer[1] - SLACK
            and inner[0] + inner[2] <= outer[0] + outer[2] + SLACK and inner[1] + inner[3] <= outer[1] + outer[3] + SLACK)


def overlap(a: Frame, b: Frame) -> float:
    width = min(a[0] + a[2], b[0] + b[2]) - max(a[0], b[0])
    height = min(a[1] + a[3], b[1] + b[3]) - max(a[1], b[1])
    return width * height if width > SLACK and height > SLACK else 0.0


def parent_path(path: str) -> str:
    return path.rsplit("/", 1)[0] if "/" in path else ""


def label(node: Dict[str, Any]) -> str:
    return node.get("title") or node.get("description") or node.get("value") or node.get("identifier") or ""


def name(node: Dict[str, Any]) -> str:
    return f"{node['role']}{'/' + node['subrole'] if node.get('subrole') else ''} “{label(node)[:40]}” at {node['path']}"


def span(frame: Frame) -> str:
    return f"x {frame[0]:.0f}..{frame[0] + frame[2]:.0f}"


WINDOW_CONTROLS = ("AXCloseButton", "AXMinimizeButton", "AXFullScreenButton", "AXZoomButton")
# The parts the layout places, found by what Accessibility reports for them, compared between the two directions.
LANDMARKS: Dict[str, Callable[[Dict[str, Any]], bool]] = {
    "rail": lambda n: n["role"] == "AXGroup" and label(n) == "Navigation",
    "room list": lambda n: n["role"] == "AXTable" and label(n) == "Rooms",
    "timeline": lambda n: n["role"] == "AXTable" and label(n) == "Messages",
    "conversation header": lambda n: n["role"] == "AXGroup" and label(n) == "Conversation header",
    "composer": lambda n: n["role"] == "AXTextArea" and "message" in label(n).lower(),
    "search field": lambda n: n.get("subrole") == "AXSearchField",
}


# MARK: One launch


class Look:
    """What one launch shows: its main window's tree and its picture."""

    def __init__(self, mode: str, tree: List[Dict[str, Any]], right_to_left: bool):
        self.mode = mode
        self.right_to_left = right_to_left
        self.tree = [n for n in tree if n["path"] == "w0" or n["path"].startswith("w0/")]
        self.by_path = {n["path"]: n for n in self.tree}
        window = self.by_path.get("w0")
        if not window or not frame_of(window):
            raise Fail(f"{mode}: the main window reports no frame through Accessibility")
        self.window: Frame = frame_of(window)  # type: ignore[assignment]
        self.picture: Optional[Picture] = None

    def find(self, what: str, match: Callable[[Dict[str, Any]], bool]) -> Dict[str, Any]:
        found = [n for n in self.tree if match(n) and frame_of(n)]
        if not found:
            raise Fail(f"{self.mode}: the window shows no {what} with a frame")
        return found[0]

    def relative(self, frame: Frame) -> Frame:
        return (frame[0] - self.window[0], frame[1] - self.window[1], frame[2], frame[3])

    def ancestors(self, path: str) -> List[Dict[str, Any]]:
        found = []
        while "/" in path:
            path = parent_path(path)
            if path in self.by_path:
                found.append(self.by_path[path])
        return found

    def visible(self, node: Dict[str, Any]) -> Frame:
        """The node's frame clipped by the scroll area holding it, relative to the window."""
        frame = frame_of(node)
        assert frame
        for ancestor in self.ancestors(node["path"]):
            outer = frame_of(ancestor)
            if ancestor["role"] == "AXScrollArea" and outer:
                left, top = max(frame[0], outer[0]), max(frame[1], outer[1])
                right = min(frame[0] + frame[2], outer[0] + outer[2])
                bottom = min(frame[1] + frame[3], outer[1] + outer[3])
                frame = (left, top, max(right - left, 0), max(bottom - top, 0))
                break
        return self.relative(frame)

    def landmark(self, what: str) -> Frame:
        return self.visible(self.find(what, LANDMARKS[what]))

    def window_buttons(self) -> Dict[str, Frame]:
        return {n["subrole"]: self.relative(frame_of(n)) for n in self.tree  # type: ignore[arg-type]
                if n.get("subrole") in WINDOW_CONTROLS and frame_of(n)}

    def message_node(self, text: str) -> Dict[str, Any]:
        """The timeline's row of the message `text` (the room list's preview of it is not one)."""
        timeline = self.find("timeline", LANDMARKS["timeline"])["path"]
        return self.find(f"message “{text[:20]}…”", lambda n: n["role"] == "AXCell" and text in label(n)
                         and n["path"].startswith(timeline + "/"))

    def message(self, text: str) -> Frame:
        return self.visible(self.message_node(text))

    def layout_faults(self) -> List[str]:
        """Elements outside their parent and overlapping siblings. Content inside a scroll area or a table may lie
        outside it (scrolled away), so containment is not asked of it; scroll bars float over their content, a table's
        columns span its rows (AppKit lists them beside the rows), and the window's close, minimise and full-screen
        buttons sit over the toolbar, by design, so those are not compared with their siblings."""
        faults = []
        children: Dict[str, List[Dict[str, Any]]] = {}
        for node in self.tree:
            frame = frame_of(node)
            if not frame or node["path"] == "w0":
                continue
            parent = self.by_path.get(parent_path(node["path"]))
            children.setdefault(parent_path(node["path"]), []).append(node)
            scrolled = any(a["role"] in ("AXScrollArea", "AXTable", "AXOutline", "AXList") for a in self.ancestors(node["path"]))
            outer = frame_of(parent) if parent else None
            if parent and outer and not scrolled and not inside(frame, outer):
                faults.append(f"{name(node)} {self.relative(frame)} lies outside its parent {name(parent)} "
                              f"{self.relative(outer)}")
        for kids in children.values():
            kids = [k for k in kids if k["role"] not in ("AXScrollBar", "AXColumn") and k.get("subrole") not in WINDOW_CONTROLS]
            for index, first in enumerate(kids):
                for second in kids[index + 1:]:
                    shared = overlap(frame_of(first), frame_of(second))  # type: ignore[arg-type]
                    if shared:
                        faults.append(f"{name(first)} and {name(second)} overlap by {shared:.0f} square points")
        return faults


def mirrored(ltr: Frame, rtl: Frame, width: float) -> bool:
    return abs(rtl[0] - (width - ltr[0] - ltr[2])) <= 2 * SLACK and abs(rtl[2] - ltr[2]) <= 2 * SLACK


# MARK: Pictures


def capture_allowed() -> bool:
    return kit.run([str(kit.AXDRIVE), "capturable"], check=False).stdout.strip() == "yes"


def pictures_wanted(t: Row) -> bool:
    """Whether this run takes the window's pictures: only when it was started with `--pictures`, and then only when this
    Mac already allows capture. Without the option the grant is not even asked about."""
    if not t.pictures:
        t.note("picture part not run: needs --pictures (no run takes a picture of a window unless asked by name); "
               "colours, message alignment and the avatar's side are not checked")
        return False
    if not capture_allowed():
        t.note("this Mac does not already allow the runner to capture a window, and the row never asks: colours, "
               "message alignment and the avatar's side are not checked")
        return False
    return True


def window_number(pid: int, frame: Frame) -> Optional[Tuple[int, Frame]]:
    """The window server's number of the process's window at `frame` (the main window's Accessibility frame)."""
    for w in kit.windows():
        bounds = (w["x"], w["y"], w["width"], w["height"])
        if w["pid"] == pid and w["layer"] == 0 and w.get("number") and all(abs(a - b) <= SLACK for a, b in zip(bounds, frame)):
            return w["number"], bounds
    return None


Colour = Tuple[int, int, int]


class Picture:
    """A window's own picture: 32-bit BGRA rows read straight from the BMP `screencapture -t bmp` writes."""

    def __init__(self, path: Path, window: Frame):
        data = path.read_bytes()
        if data[:2] != b"BM":
            raise Fail(f"{path} is not a BMP")
        offset = struct.unpack_from("<I", data, 10)[0]
        self.width, height = struct.unpack_from("<ii", data, 18)
        bits = struct.unpack_from("<H", data, 28)[0]
        if bits != 32:
            raise Fail(f"{path}: {bits}-bit pixels; only 32-bit BGRA is read")
        self.top_down = height < 0
        self.height = abs(height)
        self.pixels = memoryview(data)[offset:]
        self.scale = self.width / window[2]
        self.note = ""
        if abs(self.height / window[3] - self.scale) > 0.05:
            raise Fail(f"{path}: {self.width} x {self.height} pixels do not match the window's {window[2]:.0f} x "
                       f"{window[3]:.0f} points")

    def pixel(self, x: int, y: int) -> Tuple[int, int, int, int]:
        row_index = y if self.top_down else self.height - 1 - y
        at = (row_index * self.width + x) * 4
        b, g, r, a = self.pixels[at:at + 4]
        return r, g, b, a

    def box(self, frame: Frame) -> Tuple[int, int, int, int]:
        x0, y0 = max(int(frame[0] * self.scale), 0), max(int(frame[1] * self.scale), 0)
        x1 = min(int((frame[0] + frame[2]) * self.scale), self.width)
        y1 = min(int((frame[1] + frame[3]) * self.scale), self.height)
        return x0, y0, x1, y1

    def region(self, frame: Frame, step: int = 1) -> List[Colour]:
        """Opaque pixels inside `frame` (window points, relative to the window)."""
        x0, y0, x1, y1 = self.box(frame)
        found = []
        for y in range(y0, y1, step):
            for x in range(x0, x1, step):
                r, g, b, a = self.pixel(x, y)
                if a >= 250:
                    found.append((r, g, b))
        return found

    def background(self, frame: Frame) -> Colour:
        counts: Dict[Colour, int] = {}
        for p in self.region(frame, step=2):
            counts[p] = counts.get(p, 0) + 1
        if not counts:
            raise Fail(f"no opaque pixel in {frame}")
        return max(counts, key=counts.get)  # type: ignore[arg-type]

    def ink_lines(self, frame: Frame) -> List[Frame]:
        """The bands of ink (pixels away from the region's commonest colour) inside `frame`, top to bottom, each as
        the frame (window points) of its ink."""
        base = self.background(frame)
        x0, y0, x1, y1 = self.box(frame)
        bands: List[List[int]] = []  # [top, bottom, left, right] in pixels
        last = -10
        for y in range(y0, y1):
            xs = [x for x in range(x0, x1) if max(abs(c - b) for c, b in zip(self.pixel(x, y)[:3], base)) > INK]
            if not xs:
                continue
            if y - last > 2:
                bands.append([y, y, xs[0], xs[-1]])
            band = bands[-1]
            band[1], band[2], band[3] = y, min(band[2], xs[0]), max(band[3], xs[-1])
            last = y
        s = self.scale
        # A band shorter than a line of text is a rule or a divider (the New line), not text.
        return [(b[2] / s, b[0] / s, (b[3] - b[2] + 1) / s, (b[1] - b[0] + 1) / s) for b in bands
                if (b[1] - b[0] + 1) / s >= 8]

    def ink_area(self, frame: Frame, base: Colour) -> float:
        """The square points of ink (away from `base`) in `frame`: a 36 pt avatar fills most of its 1,296; the first
        words of a line of text in the same gutter fill a few hundred at most."""
        x0, y0, x1, y1 = self.box(frame)
        count = sum(1 for y in range(y0, y1) for x in range(x0, x1)
                    if max(abs(c - b) for c, b in zip(self.pixel(x, y)[:3], base)) > INK)
        return count / (self.scale * self.scale)


def luminance(colour: Colour) -> float:
    def linear(channel: int) -> float:
        value = channel / 255
        return value / 12.92 if value <= 0.03928 else ((value + 0.055) / 1.055) ** 2.4
    r, g, b = colour
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)


def ratio(a: float, b: float) -> float:
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)


def surface(picture: Picture, frame: Frame) -> float:
    """The median luminance of a surface (its background dominates it)."""
    pixels = picture.region(frame, step=4)
    if not pixels:
        raise Fail(f"no opaque pixel in {frame}")
    return statistics.median(luminance(p) for p in pixels)


def text_contrast(picture: Picture, frame: Frame) -> Optional[float]:
    """The contrast of a text's glyphs against its own background: the background is the commonest colour in its
    frame, the ink every pixel away from it, measured at the 80th percentile of the ink's ratios."""
    base = picture.background(frame)
    ink = [p for p in picture.region(frame) if max(abs(c - b) for c, b in zip(p, base)) > INK]
    if len(ink) < 30:
        return None
    level = luminance(base)
    ratios = sorted(ratio(luminance(p), level) for p in ink)
    return ratios[int(len(ratios) * 0.8)]


def capture(t: Row, app: kit.App, look: "Look") -> Picture:
    if not t.pictures:
        raise kit.SetupError("a picture of a window was asked for in a run started without --pictures")
    mode = look.mode
    number, window = t.wait(f"{mode}: the window server to list the main window", lambda: window_number(app.pid, look.window), 30)
    raw = t.folder / f"k7-{mode}.bmp"

    def shot() -> bool:
        raw.unlink(missing_ok=True)
        result = kit.run(["/usr/sbin/screencapture", "-x", "-o", f"-l{number}", "-t", "bmp", str(raw)], check=False)
        return result.returncode == 0 and raw.exists()
    t.wait(f"{mode}: a picture of window {number}", shot, 30, interval=2)
    PICTURES.mkdir(parents=True, exist_ok=True)
    kept = PICTURES / f"{mode}.png"
    kit.run(["/usr/bin/sips", "-s", "format", "png", str(raw), "--out", str(kept)], check=False)
    picture = Picture(raw, window)
    picture.note = f"{mode}: captured window {number} alone ({picture.width} x {picture.height} pixels), kept as {kept}"
    return picture


# MARK: Checks


def mac_settings() -> str:
    """The Mac's own appearance and languages, read only."""
    style = subprocess.run(["/usr/bin/defaults", "read", "-g", "AppleInterfaceStyle"], capture_output=True, text=True)
    languages = subprocess.run(["/usr/bin/defaults", "read", "-g", "AppleLanguages"], capture_output=True, text=True)
    return f"style {style.stdout.strip() or 'Light'}, languages {' '.join(languages.stdout.split())}"


def answered(action: Callable[[], None]) -> bool:
    """Runs a driver action; False when Accessibility answered that the process has no windows, which on a busy Mac
    clears a moment later (the window had just been read). Any other failure stands."""
    try:
        action()
        return True
    except Fail as failure:
        if "no windows" in str(failure):
            return False
        raise


def show_room(t: Row, app: kit.App) -> None:
    steps.wait_shows_anywhere(t, app, ROOM, 60)
    t.wait(f"the room “{ROOM}” to be selected", lambda: answered(lambda: app.select(f"role=AXCell;label={ROOM}")), 30)
    app.wait_for(f"the composer of “{ROOM}”", 30, role="AXTextArea", label="Message")
    t.wait("both messages in the transcript", lambda: steps.transcript_shows(app, ROOM, LTR_TEXT)
           and steps.transcript_shows(app, ROOM, RTL_TEXT), 60)


def check_direction(t: Row, look: Look) -> None:
    width = look.window[2]
    buttons = look.window_buttons()
    if not {"AXCloseButton", "AXMinimizeButton"} <= set(buttons) or len(buttons) < 3:
        raise Fail(f"{look.mode}: the window's close, minimise and full-screen buttons are not all reported "
                   f"({sorted(buttons)})")
    close = buttons["AXCloseButton"]
    third = buttons.get("AXFullScreenButton") or buttons["AXZoomButton"]
    outward = close[0] > third[0] if look.right_to_left else close[0] < third[0]
    edge = close[0] > width / 2 if look.right_to_left else close[0] < width / 2
    t.check(outward and edge, f"{look.mode}: AppKit laid the window out {'right to left' if look.right_to_left else 'left to right'}: "
                              f"close at x {close[0]:.0f}, full screen at {third[0]:.0f}, window {width:.0f} wide")
    rooms, timeline = look.landmark("room list"), look.landmark("timeline")
    side = centre_x(rooms) > centre_x(timeline) if look.right_to_left else centre_x(rooms) < centre_x(timeline)
    t.check(side, f"{look.mode}: the room list ({span(rooms)}) is {'right' if look.right_to_left else 'left'} of the "
                  f"timeline ({span(timeline)})")


def check_appearance(t: Row, look: Look) -> None:
    """The launch drew the appearance it was given: the timeline's surface is light, or dark in dark."""
    assert look.picture
    level = surface(look.picture, look.landmark("timeline"))
    if look.mode == "dark":
        t.check(level < 0.1, f"{look.mode}: the timeline is dark (median luminance {level:.2f})")
    else:
        t.check(level > 0.5, f"{look.mode}: the timeline is light (median luminance {level:.2f})")


def check_messages(t: Row, look: Look) -> None:
    """Where each message's text and the avatar sit, read from the picture inside the message rows' frames."""
    picture = look.picture
    assert picture
    for text, own_rtl in ((LTR_TEXT, False), (RTL_TEXT, True)):
        cell = look.message(text)
        # The text column: the row without its leading avatar gutter.
        column = (cell[0], cell[1], cell[2] - GUTTER, cell[3]) if look.right_to_left else \
            (cell[0] + GUTTER, cell[1], cell[2] - GUTTER, cell[3])
        lines = picture.ink_lines(column)
        if not lines:
            raise Fail(f"{look.mode}: no ink in the row of the {'right-to-left' if own_rtl else 'left-to-right'} message "
                       f"({span(cell)})")
        body = lines[-1]  # the last line of ink is the message's text; a name line, if any, is above it
        sits = centre_x(body) > centre_x(column) if own_rtl else centre_x(body) < centre_x(column)
        t.check(sits, f"{look.mode}: the {'right-to-left' if own_rtl else 'left-to-right'} message's text sits on the "
                      f"{'right' if own_rtl else 'left'} by its own direction (ink {span(body)} in a text column "
                      f"{span(column)})")
    first = look.message(LTR_TEXT)  # the first message of the sender, so the row with the avatar
    left = (first[0], first[1], GUTTER, first[3])
    right = (first[0] + first[2] - GUTTER, first[1], GUTTER, first[3])
    leading, trailing = (right, left) if look.right_to_left else (left, right)
    # Ink is measured against the whole row's background: in a gutter the avatar fills, the avatar's own colour would
    # be the commonest.
    base = picture.background(first)
    area_leading, area_trailing = picture.ink_area(leading, base), picture.ink_area(trailing, base)
    t.check(area_leading >= 500 and area_trailing < 300,
            f"{look.mode}: the avatar is on the {'right' if look.right_to_left else 'left'}, the leading side "
            f"({area_leading:.0f} square points of ink in the leading gutter, {area_trailing:.0f} in the trailing one)")


def check_layout(t: Row, look: Look) -> None:
    faults = look.layout_faults()
    if faults:
        raise Fail(f"{look.mode}: {len(faults)} clipped or overlapping elements: " + "; ".join(faults[:8]))
    t.note(f"{look.mode}: {len(look.tree)} elements, none outside its parent, no two siblings overlapping")


def check_mirror(t: Row, ltr: Look, rtl: Look) -> None:
    if abs(ltr.window[2] - rtl.window[2]) > SLACK:
        raise Fail(f"the left-to-right and right-to-left windows differ in width ({ltr.window[2]:.0f} and "
                   f"{rtl.window[2]:.0f}), so their frames cannot be compared")
    width = ltr.window[2]
    wrong = []
    for what in LANDMARKS:
        before, after = ltr.landmark(what), rtl.landmark(what)
        if not mirrored(before, after, width):
            wrong.append(f"the {what} ({span(before)} left to right, {span(after)} right to left)")
    t.check(not wrong, f"in a window {width:.0f} wide, " + ("these do not mirror: " + "; ".join(wrong) if wrong else
                       f"the {', '.join(LANDMARKS)} take the mirrored frames of the left-to-right window"))


def check_colours(t: Row, looks: Dict[str, Look]) -> None:
    levels = {}
    for mode in ("light", "dark"):
        look = looks[mode]
        assert look.picture
        levels[mode] = {what: surface(look.picture, look.landmark(what)) for what in ("room list", "timeline")}
    t.note("median luminance: " + "; ".join(f"{mode}: " + ", ".join(f"{k} {v:.2f}" for k, v in found.items())
                                            for mode, found in levels.items()))
    t.check(levels["dark"]["room list"] < levels["light"]["room list"],
            f"the room list is darker in dark ({levels['dark']['room list']:.2f}) than in light "
            f"({levels['light']['room list']:.2f})")
    for look in looks.values():
        assert look.picture
        texts = [(look.visible(n), label(n)[:30]) for n in look.tree if frame_of(n) and label(n)
                 and n["role"] in ("AXStaticText", "AXCell")]
        measured = []
        for frame, words in texts:
            if frame[2] < 8 or frame[3] < 8:
                continue
            found = text_contrast(look.picture, frame)
            if found:
                measured.append((found, words))
        if len(measured) < 5:
            raise Fail(f"{look.mode}: only {len(measured)} texts to measure in the picture")
        low = [m for m in measured if m[0] < CONTRAST_FLOOR]
        if low:
            raise Fail(f"{look.mode}: {len(low)} of {len(measured)} texts are under the contrast floor {CONTRAST_FLOOR}: "
                       + "; ".join(f"“{v}” {r:.1f}" for r, v in sorted(low)[:6]))
        worst = min(measured)
        t.note(f"{look.mode}: {len(measured)} texts measured against their own background, the lowest contrast "
               f"{worst[0]:.1f} (“{worst[1]}”)")


def check_self_report(t: Row, pids: Dict[str, int]) -> None:
    """Notes whether the app's own log says which appearance and layout direction it runs in. It is evidence, not a
    gate: what the window shows is checked above from outside."""
    words = ("appearance", "darkaqua", "dark mode", "right-to-left", "right to left", "righttoleft", "layout direction")
    for mode, pid in pids.items():
        entries = t.log(f'processID == {pid} AND subsystem == "{SUBSYSTEM}"')
        said = [e["eventMessage"] for e in entries if any(w in e["eventMessage"].lower() for w in words)]
        t.note(f"{mode}: the app's log ({len(entries)} entries) " + (f"says: {said[0][:120]}" if said else
               "never says which appearance or layout direction it runs in"))


# MARK: The row


def quit_app(t: Row, app: kit.App) -> None:
    """Quits through the menu; Accessibility now and then answers a busy process's menu bar with an error that clears
    a moment later (seen as kAXErrorAPIDisabled), so a missing menu bar is asked again, three times at most."""
    for attempt in range(3):
        try:
            app.quit()
            return
        except Fail as failure:
            if "no menu bar" not in str(failure) or attempt == 2:
                raise
            t.note(f"the menu bar was not reported ({failure}); asking again")
            t.wait("the menu bar to be reported", lambda: app.ax("tree", "0", check=False).returncode == 0, 10)


def send_with_link(user: matrix.User, room: str, text: str, url: str) -> str:
    """A message whose first word is a link (the link is the message's own element, were it exposed)."""
    first, rest = text.split(" ", 1)
    content = {"msgtype": "m.text", "body": text, "format": "org.matrix.custom.html",
               "formatted_body": f'<a href="{url}">{first}</a> {rest}'}
    return user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
                     content)["event_id"]


def steady_look(t: Row, app: kit.App, mode: str, pictures: bool) -> Optional[Look]:
    """The window's tree, and its picture taken between two reads of the tree that agree on where the window and both
    messages are; None while the window still moves (the timeline settles its scroll after the room opens)."""
    first = whole_tree(app)
    if not first:
        return None
    look = Look(mode, first, mode == "right-to-left")
    if pictures:
        look.picture = capture(t, app, look)
    second = whole_tree(app)
    places = lambda tree: [n.get("frame") for n in tree if n["path"] == "w0" or (n["role"] == "AXCell" and any(  # noqa: E731
        text in label(n) for text in (LTR_TEXT, RTL_TEXT)))]
    if not second or places(first) != places(second):
        return None
    if look.picture:
        t.note(look.picture.note)
    (t.folder / f"k7-{mode}-tree.json").write_text("\n".join(json.dumps(n, ensure_ascii=False) for n in first))
    return look


def whole_tree(app: kit.App) -> List[Dict[str, Any]]:
    """The tree once it holds the main window and both messages: Accessibility now and then answers a busy process
    with an error that clears a moment later, and the tree then comes back empty."""
    tree = app.tree()
    window = any(n["path"] == "w0" and frame_of(n) for n in tree)
    messages = all(any(n["role"] == "AXCell" and text in label(n) for n in tree) for text in (LTR_TEXT, RTL_TEXT))
    return tree if window and messages else []


@row("K7", "Light, dark and right-to-left", unlocked=True)
def k7(t: Row) -> None:
    before = mac_settings()
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room(ROOM, invite=[alice.user_id])
    alice.join(room)
    send_with_link(bob, room, LTR_TEXT, "https://ltr.example/docs")
    send_with_link(bob, room, RTL_TEXT, "https://rtl.example/docs")
    pictures = pictures_wanted(t)
    if pictures:
        shutil.rmtree(PICTURES, ignore_errors=True)
    looks: Dict[str, Look] = {}
    pids: Dict[str, int] = {}
    for index, (mode, arguments) in enumerate(MODES):
        app = t.launch(agent=False, arguments=arguments)
        pids[mode] = app.pid
        t.note(f"{mode}: launched pid {app.pid} with {' '.join(arguments)}")
        if index == 0:
            steps.sign_in(t, app, server, alice)
        show_room(t, app)
        look = looks[mode] = t.wait(f"{mode}: the window to hold still between two reads of its tree",
                                    lambda: steady_look(t, app, mode, pictures), 120, interval=1)
        children = look.message_node(LTR_TEXT)["children"]
        t.note(f"{mode}: the message row with a link and an avatar exposes {children} children through Accessibility")
        check_direction(t, look)
        check_layout(t, look)
        if pictures:
            check_appearance(t, look)
            check_messages(t, look)
        quit_app(t, app)
    check_mirror(t, looks["light"], looks["right-to-left"])
    if pictures:
        check_colours(t, looks)
    check_self_report(t, pids)
    after = mac_settings()
    t.check(before == after, f"the Mac's own settings are unchanged ({after})")
    if not pictures:
        # Dark mode, right-to-left alignment and the 4.5:1 contrast are in the row's promise and only pictures show
        # them: a run without them is not a pass.
        raise kit.Skip("not run in full: the picture part (dark mode, message alignment, the avatar's side, 4.5:1 "
                       "contrast) needs --pictures and a Mac that already allows capture; the Accessibility parts passed")
