"""K7. Light, dark and right-to-left, each selected for the row's own process only.

AppKit reads `-Key value` launch arguments as the process's own defaults (the argument domain), so the row launches
the real bundle three times on one data root, with the appearance and the language direction given that way. The
Mac's own appearance and languages are never written; the row reads them before and after and checks they did not
change.

Each launch is checked from outside the app:
- Accessibility frames: AppKit's own window buttons (close, minimise, zoom) show the layout direction AppKit gave the
  process; the room list and the conversation swap sides right to left and mirror the left-to-right frames; each
  message row's avatar sits on the leading side; a message's link (exposed as its own element) shows where the
  paragraph's text sits, so a right-to-left message must sit on the right and a left-to-right one on the left in both
  layouts; no element lies outside its parent and no two siblings overlap.
- The window's own picture, by its window number (`screencapture -l`, never the screen, and only when this Mac
  already allows capture so that nothing is prompted): the main surfaces are light in light and dark in dark, and
  text meets a contrast floor against its own background. The pictures are kept for a person's eye.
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
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row

SUBSYSTEM = "app.fabric.mac.dev"
LIGHT = ["-AppleInterfaceStyle", "Light"]
DARK = ["-AppleInterfaceStyle", "Dark"]
RIGHT_TO_LEFT = LIGHT + ["-AppleLanguages", "(ar)", "-AppleTextDirection", "YES",
                         "-NSForceRightToLeftWritingDirection", "YES"]
MODES = (("light", LIGHT), ("dark", DARK), ("right-to-left", RIGHT_TO_LEFT))
ROOM = "Directions"
LTR_LINK, LTR_TAIL = "Docs", " first, then the rest of the plan for the week"
RTL_LINK, RTL_TAIL = "رابط", " أولاً ثم بقية خطة الأسبوع كلها"
PICTURES = kit.WORK / "k7"
# Text must stand out from its own background by at least this ratio (WCAG's floor for body text is 4.5; anti-aliased
# glyphs never reach their full colour on every pixel, so the measure takes the 98th percentile of the pixels' ratios).
CONTRAST_FLOOR = 4.5
SLACK = 1.5  # points of rounding tolerated between frames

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


# MARK: One launch


class Look:
    """What one launch shows: its main window's tree, the landmarks found in it and its picture."""

    def __init__(self, mode: str, tree: List[Dict[str, Any]]):
        self.mode = mode
        self.tree = [n for n in tree if n["path"] == "w0" or n["path"].startswith("w0/")]
        self.by_path = {n["path"]: n for n in self.tree}
        window = self.by_path.get("w0")
        if not window or not frame_of(window):
            raise Fail(f"{mode}: the main window reports no frame through Accessibility")
        self.window: Frame = frame_of(window)  # type: ignore[assignment]
        self.picture: Optional[Picture] = None

    def find(self, what: str, match) -> Dict[str, Any]:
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

    def window_buttons(self) -> Dict[str, Frame]:
        buttons = {}
        for subrole, key in (("AXCloseButton", "close"), ("AXMinimizeButton", "minimise"), ("AXZoomButton", "zoom")):
            node = next((n for n in self.tree if n.get("subrole") == subrole and frame_of(n)), None)
            if node:
                buttons[key] = self.relative(frame_of(node))  # type: ignore[arg-type]
        return buttons

    def room_list(self) -> Frame:
        node = self.find("room list", lambda n: n["role"] in ("AXTable", "AXOutline")
                         and any(ROOM in label(c) for c in self.tree if c["path"].startswith(n["path"] + "/")))
        return self.visible(node)

    def composer(self) -> Frame:
        return self.relative(frame_of(self.find("composer", lambda n: n["role"] == "AXTextArea"
                                                and "message" in (n.get("description", "") + n.get("placeholder", "")
                                                                  + n.get("title", "")).lower())))  # type: ignore[arg-type]

    def visible(self, node: Dict[str, Any]) -> Frame:
        """The node's frame clipped by the scroll area holding it, relative to the window."""
        frame = frame_of(node)
        assert frame
        for ancestor in self.ancestors(node["path"]):
            if ancestor["role"] == "AXScrollArea" and frame_of(ancestor):
                outer = frame_of(ancestor)
                assert outer
                left, top = max(frame[0], outer[0]), max(frame[1], outer[1])
                right = min(frame[0] + frame[2], outer[0] + outer[2])
                bottom = min(frame[1] + frame[3], outer[1] + outer[3])
                frame = (left, top, max(right - left, 0), max(bottom - top, 0))
                break
        return self.relative(frame)

    def link(self, text: str) -> Tuple[Frame, Frame, Optional[Frame]]:
        """The link `text` inside a message, the message row holding it and that row's avatar button, if any."""
        node = self.find(f"link “{text}” in a message", lambda n: label(n).strip() == text and n["role"] != "AXRow")
        holder = next((a for a in self.ancestors(node["path"]) if a["role"] in ("AXGroup", "AXRow") and frame_of(a)
                       and frame_of(a)[2] > 3 * frame_of(node)[2]), None)  # type: ignore[index]
        if not holder:
            raise Fail(f"{self.mode}: the link “{text}” has no message row around it")
        avatar = next((n for n in self.tree if parent_path(n["path"]) == holder["path"] and n["role"] == "AXButton"
                       and frame_of(n) and frame_of(n)[2] <= 64 and frame_of(n)[3] <= 64), None)  # type: ignore[index]
        return (self.relative(frame_of(node)), self.relative(frame_of(holder)),  # type: ignore[arg-type]
                self.relative(frame_of(avatar)) if avatar else None)  # type: ignore[arg-type]

    def layout_faults(self) -> List[str]:
        """Elements outside their parent and overlapping siblings. Content inside a scroll area may lie outside it
        (scrolled away), so containment stops at a scroll area; a scroll area's scroll bars float over its content
        by design, so they are not compared with their siblings."""
        faults = []
        children: Dict[str, List[Dict[str, Any]]] = {}
        for node in self.tree:
            frame = frame_of(node)
            if not frame or node["path"] == "w0":
                continue
            parent = self.by_path.get(parent_path(node["path"]))
            children.setdefault(parent_path(node["path"]), []).append(node)
            scrolled = any(a["role"] in ("AXScrollArea", "AXTable", "AXOutline", "AXList") for a in self.ancestors(node["path"]))
            if parent and frame_of(parent) and not scrolled and not inside(frame, frame_of(parent)):  # type: ignore[arg-type]
                faults.append(f"{name(node)} {self.relative(frame)} lies outside its parent {name(parent)} "
                              f"{self.relative(frame_of(parent))}")  # type: ignore[arg-type]
        for path, kids in children.items():
            kids = [k for k in kids if k["role"] != "AXScrollBar"]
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


def window_number(pid: int) -> Optional[Tuple[int, Frame]]:
    own = [w for w in kit.windows() if w["pid"] == pid and w["layer"] == 0 and w.get("number")]
    if not own:
        return None
    biggest = max(own, key=lambda w: w["width"] * w["height"])
    return biggest["number"], (biggest["x"], biggest["y"], biggest["width"], biggest["height"])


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
        self.window = window
        self.scale = self.width / window[2]

    def pixel(self, x: int, y: int) -> Tuple[int, int, int, int]:
        row_index = y if self.top_down else self.height - 1 - y
        at = (row_index * self.width + x) * 4
        b, g, r, a = self.pixels[at:at + 4]
        return r, g, b, a

    def region(self, frame: Frame, step: int = 1) -> List[Tuple[int, int, int]]:
        """Opaque pixels inside `frame` (window points, relative to the window)."""
        x0, y0 = max(int(frame[0] * self.scale), 0), max(int(frame[1] * self.scale), 0)
        x1 = min(int((frame[0] + frame[2]) * self.scale), self.width)
        y1 = min(int((frame[1] + frame[3]) * self.scale), self.height)
        found = []
        for y in range(y0, y1, step):
            for x in range(x0, x1, step):
                r, g, b, a = self.pixel(x, y)
                if a >= 250:
                    found.append((r, g, b))
        return found


def luminance(colour: Tuple[int, int, int]) -> float:
    def linear(channel: int) -> float:
        value = channel / 255
        return value / 12.92 if value <= 0.03928 else ((value + 0.055) / 1.055) ** 2.4
    r, g, b = colour
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)


def ratio(a: float, b: float) -> float:
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)


def surface(picture: Picture, frame: Frame) -> Optional[float]:
    """The median luminance of a surface (its background dominates it)."""
    pixels = picture.region(frame, step=4)
    return statistics.median(luminance(p) for p in pixels) if pixels else None


def text_contrast(picture: Picture, frame: Frame) -> Optional[Tuple[float, float]]:
    """The contrast of a text element's glyphs against its own background: the background is the commonest colour in
    its frame, the ink the 98th percentile of the pixels' ratios to it. Returns (ratio, background luminance)."""
    pixels = picture.region(frame)
    if len(pixels) < 50:
        return None
    counts: Dict[Tuple[int, int, int], int] = {}
    for p in pixels:
        counts[p] = counts.get(p, 0) + 1
    background = luminance(max(counts, key=counts.get))  # type: ignore[arg-type]
    ratios = sorted(ratio(luminance(p), background) for p in pixels)
    return ratios[int(len(ratios) * 0.98)], background


def capture(t: Row, app: kit.App, mode: str) -> Optional[Picture]:
    found = window_number(app.pid)
    if not found:
        raise Fail(f"{mode}: the app has no window on screen to capture")
    number, window = found
    raw = t.folder / f"k7-{mode}.bmp"
    result = kit.run(["/usr/sbin/screencapture", "-x", "-o", f"-l{number}", "-t", "bmp", str(raw)], check=False)
    if result.returncode != 0 or not raw.exists():
        raise Fail(f"{mode}: screencapture of window {number} failed: {result.stderr.strip()}")
    PICTURES.mkdir(parents=True, exist_ok=True)
    kept = PICTURES / f"{mode}.png"
    kit.run(["/usr/bin/sips", "-s", "format", "png", str(raw), "--out", str(kept)], check=False)
    picture = Picture(raw, window)
    t.note(f"{mode}: captured window {number} alone ({picture.width} x {picture.height} pixels), kept as {kept}")
    return picture


# MARK: The row


def mac_settings() -> str:
    """The Mac's own appearance and languages, read only."""
    style = subprocess.run(["/usr/bin/defaults", "read", "-g", "AppleInterfaceStyle"], capture_output=True, text=True)
    languages = subprocess.run(["/usr/bin/defaults", "read", "-g", "AppleLanguages"], capture_output=True, text=True)
    return f"style {style.stdout.strip() or 'Light'}, languages {' '.join(languages.stdout.split())}"


def send_with_link(user: matrix.User, room: str, link: str, tail: str, url: str) -> str:
    content = {"msgtype": "m.text", "body": link + tail, "format": "org.matrix.custom.html",
               "formatted_body": f'<a href="{url}">{link}</a>{tail}'}
    return user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
                     content)["event_id"]


def show_room(t: Row, app: kit.App) -> None:
    steps.wait_shows(t, app, ROOM, 60)
    app.select(f"role=AXCell;label={ROOM}")
    app.wait_for(f"the composer of “{ROOM}”", 30, role="AXTextArea", label="Message")
    t.wait("both messages' links in the window", lambda: steps.shows(app, LTR_LINK) and steps.shows(app, RTL_LINK), 60)


def look_at(t: Row, app: kit.App, mode: str, pictures: bool) -> Look:
    tree = app.tree()
    (t.folder / f"k7-{mode}-tree.json").write_text("\n".join(json.dumps(n, ensure_ascii=False) for n in tree))
    look = Look(mode, tree)
    buttons = look.window_buttons()
    if set(buttons) != {"close", "minimise", "zoom"}:
        raise Fail(f"{mode}: the window's close, minimise and zoom buttons are not all reported ({sorted(buttons)})")
    look.picture = capture(t, app, mode) if pictures else None
    return look


def check_direction(t: Row, look: Look, right_to_left: bool) -> None:
    width = look.window[2]
    buttons = look.window_buttons()
    close, zoom = buttons["close"], buttons["zoom"]
    if right_to_left:
        t.check(close[0] > width / 2 and close[0] > zoom[0],
                f"{look.mode}: AppKit laid the window out right to left: close at x {close[0]:.0f}, zoom at "
                f"{zoom[0]:.0f}, in a window {width:.0f} wide")
    else:
        t.check(close[0] < width / 2 and close[0] < zoom[0],
                f"{look.mode}: AppKit laid the window out left to right: close at x {close[0]:.0f}, zoom at {zoom[0]:.0f}")
    rooms, composer = look.room_list(), look.composer()
    if right_to_left:
        t.check(centre_x(rooms) > centre_x(composer),
                f"{look.mode}: the room list (x {rooms[0]:.0f}..{rooms[0] + rooms[2]:.0f}) is right of the conversation's "
                f"composer (x {composer[0]:.0f}..{composer[0] + composer[2]:.0f})")
    else:
        t.check(centre_x(rooms) < centre_x(composer),
                f"{look.mode}: the room list (x {rooms[0]:.0f}..{rooms[0] + rooms[2]:.0f}) is left of the conversation's "
                f"composer (x {composer[0]:.0f}..{composer[0] + composer[2]:.0f})")
    for text, own_rtl in ((LTR_LINK, False), (RTL_LINK, True)):
        link, holder, avatar = look.link(text)
        side = "right" if own_rtl else "left"
        sits = centre_x(link) > centre_x(holder) if own_rtl else centre_x(link) < centre_x(holder)
        t.check(sits, f"{look.mode}: the {'right-to-left' if own_rtl else 'left-to-right'} message's first word "
                      f"“{text}” sits on the {side} of its row by its own direction (link x {link[0]:.0f}..{link[0] + link[2]:.0f}, "
                      f"row x {holder[0]:.0f}..{holder[0] + holder[2]:.0f})")
        if avatar:
            leading = centre_x(avatar) > centre_x(holder) if right_to_left else centre_x(avatar) < centre_x(holder)
            t.check(leading, f"{look.mode}: the message row's avatar (x {avatar[0]:.0f}) is on the row's leading side")
        else:
            t.note(f"{look.mode}: the row of “{text}” exposes no avatar button (a continuation row), so the avatar's side "
                   f"is not checked for it")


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
    for what, frames in (("room list", (ltr.room_list(), rtl.room_list())), ("composer", (ltr.composer(), rtl.composer()))):
        t.check(mirrored(frames[0], frames[1], width),
                f"the {what} mirrors: x {frames[0][0]:.0f} width {frames[0][2]:.0f} left to right, x {frames[1][0]:.0f} "
                f"width {frames[1][2]:.0f} right to left, in a window {width:.0f} wide")


def check_colours(t: Row, looks: Dict[str, Look]) -> None:
    light, dark = looks["light"], looks["dark"]
    assert light.picture and dark.picture
    levels = {}
    for look in (light, dark):
        rooms, composer = look.room_list(), look.composer()
        conversation = (composer[0], max(composer[1] - 200, 0), composer[2], 150)
        levels[look.mode] = (surface(look.picture, rooms), surface(look.picture, conversation))  # type: ignore[arg-type]
    t.note("median luminance of the room list and the conversation: " + "; ".join(
        f"{mode} {a:.2f} and {b:.2f}" for mode, (a, b) in levels.items() if a is not None and b is not None))
    for index, what in enumerate(("room list", "conversation")):
        bright, dim = levels["light"][index], levels["dark"][index]
        if bright is None or dim is None:
            raise Fail(f"the {what}'s picture holds no opaque pixel")
        t.check(bright > 0.4 and dim < 0.1 and bright > dim * 4,
                f"the {what} is light in light (luminance {bright:.2f}) and dark in dark ({dim:.2f})")
    for look in looks.values():
        if not look.picture:
            continue
        measured = []
        for node in look.tree:
            frame = frame_of(node)
            if node["role"] != "AXStaticText" or not node.get("value") or not frame:
                continue
            relative = look.visible(node)
            if relative[2] < 8 or relative[3] < 8:
                continue
            found = text_contrast(look.picture, relative)
            if found:
                measured.append((found[0], node["value"][:30], found[1]))
        if not measured:
            raise Fail(f"{look.mode}: no text to measure in the picture")
        low = [m for m in measured if m[0] < CONTRAST_FLOOR]
        worst = min(measured)
        if low:
            raise Fail(f"{look.mode}: {len(low)} of {len(measured)} texts are under the contrast floor {CONTRAST_FLOOR}: "
                       + "; ".join(f"“{v}” {r:.1f}" for r, v, _ in sorted(low)[:6]))
        t.note(f"{look.mode}: {len(measured)} texts measured, the lowest contrast {worst[0]:.1f} (“{worst[1]}”)")


def check_self_report(t: Row, pids: Dict[str, int]) -> None:
    words = ("appearance", "darkaqua", "dark mode", "right-to-left", "right to left", "righttoleft", "layout direction")
    for mode, pid in pids.items():
        entries = t.log(f'processID == {pid} AND subsystem == "{SUBSYSTEM}"')
        said = [e["eventMessage"] for e in entries if any(w in e["eventMessage"].lower() for w in words)]
        t.note(f"{mode}: the app's log ({len(entries)} entries) " + (f"says: {said[0][:120]}" if said else
               "never says which appearance or layout direction it runs in (missing; see the defect file)"))


@row("K7", "Light, dark and right-to-left", unlocked=True)
def k7(t: Row) -> None:
    before = mac_settings()
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room(ROOM, invite=[alice.user_id])
    alice.join(room)
    send_with_link(bob, room, LTR_LINK, LTR_TAIL, "https://ltr.example/docs")
    send_with_link(bob, room, RTL_LINK, RTL_TAIL, "https://rtl.example/docs")
    pictures = capture_allowed()
    if pictures:
        shutil.rmtree(PICTURES, ignore_errors=True)
    else:
        t.note("this Mac does not already allow screen capture for the runner, and the row never asks; colours are "
               "not checked")
    looks: Dict[str, Look] = {}
    pids: Dict[str, int] = {}
    for index, (mode, arguments) in enumerate(MODES):
        app = t.launch(agent=False, arguments=arguments)
        pids[mode] = app.pid
        t.note(f"{mode}: launched pid {app.pid} with {' '.join(arguments)}")
        if index == 0:
            steps.sign_in(t, app, server, alice)
        show_room(t, app)
        looks[mode] = look_at(t, app, mode, pictures)
        check_direction(t, looks[mode], mode == "right-to-left")
        check_layout(t, looks[mode])
        app.quit()
    check_mirror(t, looks["light"], looks["right-to-left"])
    if pictures:
        check_colours(t, looks)
    check_self_report(t, pids)
    after = mac_settings()
    t.check(before == after, f"the Mac's own settings are unchanged ({after})")
