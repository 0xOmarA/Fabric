"""K23: every card the app draws inside its own window stays in the content area below the title bar and can show each
of its rows (the owner's report of 2026-11-23: "the search bar at the top always sits above everything": a message's
More menu under the search field and cut by the window's edges, the Seen By list under the window buttons, the search
field, back, forward and Help).

The row signs alice in to a room of 13 of her messages, the last one read by 25 people, and at the smallest window
Fabric allows and at 1200 x 800 opens, through Accessibility (no front is needed, no key goes to the session): the More
menu of the topmost message shown and of the last one, the Seen By list from it, the reaction picker, the Delete
Message modal, the search field's suggestions and the From popover of the results page. For each card it reads the
frames, in screen points:
- no card meets a title bar control (the three window buttons, back, forward, the search field, Help); the search
  field's own suggestions are the field's surface and meet only the field;
- every card lies inside the window, and every card but the suggestions lies below the lowest title bar control;
- a menu card's first row shows whole as it opens, and its last row shows whole once it is scrolled to its end with
  wheel events posted to the copy's own process (a card that clips a row and cannot scroll to it fails);
- at 620, where the Seen By list has no room beside the menu, it replaces the menu's rows in the same card under a
  Back row, which stays whole at the card's top after the list is scrolled to its end (the lead's decision of
  2026-11-24); at 1200 it opens as a second card beside the menu;
- at 620 the More menu of the topmost message, taller than the window, says it scrolls, read from the window's own
  picture (`App.in_app_picture`): a scroller knob down its trailing edge, and, as it opens and once scrolled to its end,
  a fade at the edge with more rows beyond it wherever a row's words lie under it (they are drawn fainter there than
  the menu's other rows) and none at the other edge (the lead's decision of 2026-11-24);
- at 1200 a real click on the ⋯ (More actions) of the topmost and of the last message's hover bar, with the copy
  brought forward (its hover bar answers the pointer only in the key window) and the front given back, opens the menu
  clear of its bar (the owner's decision of 2026-11-24): its trailing edge at the ⋯'s, its top 4 pt under the bar or,
  flipped up near the foot, its bottom 4 pt over it, the bar whole beside it.
It then opens the in-window sheets (Report Message on a reader's message, Forward, the conversation's details and its
Edit topic) and the sticker picker at both sizes, and the list pane foot's "N more…" details at 760 x 480, and holds
each to the same placement.
What it cannot see: pixels other than those fades (a frame says where a view is, not what is drawn over it), and cards
in windows of their own (the composer's suggestion panel, the composer's emoji popover, system menus), which macOS
places. With K23_PICTURES set to a folder it also saves the window there after each menu opens (the window as the copy
draws itself, no screen capture), and with K23_APPEARANCE=light the copy runs in the light appearance.

    scripts/acceptance.sh --only K23 --instance <n>
"""

from __future__ import annotations

import os
import re
import statistics
import struct
import subprocess
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import backends
import kit
import matrix
import notify
import rows_h as h
import steps
from kit import Fail, Row, row

Frame = Tuple[float, float, float, float]
BAR_SUBROLES = ("AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton", "AXSearchField")
ROOM = "Card room"


def hover_state(app: Any) -> str:
    """The transcript's hover as the app holds it (`TranscriptHoverProbe`, read in-app, as K27 reads it): the hovered row,
    the pointer's place, the bar, the key window and the screen's cursor and height; why not, when it cannot be read."""
    import rows_b30 as b30
    try:
        probes = [entry for entry in b30.record_now(app) if entry.get("kind") == "hover"]
    except Fail as failure:
        return f"not read: {str(failure)[:80]}"
    return "; ".join(str(part.get("name")) for probe in probes for part in probe.get("parts", [])) or "no probe"


def move_arrival(app: Any, before: Optional[int], target: Frame) -> str:
    """Whether a real pointer move to `target` (screen points from the top left) reached the app: "reached ...", "NOT
    reached ..." when the copy took no move since `before` or its last move lies outside `target`, or "not counted ..."
    when the copy cannot say (no in-app socket, or a copy built before the count)."""
    counts = app.received_clicks() or {}
    if before is None or "moved" not in counts:
        return "not counted (the copy does not count moves)"
    state = hover_state(app)
    height = next((int(part.split()[1]) for part in state.split("; ") if part.startswith("screen-height ")), 0)
    last = (counts.get("moved-x", 0), height - counts.get("moved-y", 0))
    inside = target[0] <= last[0] <= target[0] + target[2] and target[1] <= last[1] <= target[1] + target[3]
    words = f"{counts['moved'] - before} move(s) since the step began, the last at {last} (top-left points), the message at {target}"
    return ("reached: " if counts["moved"] > before and inside else "NOT reached: ") + words


def frame_of(node: Dict[str, Any]) -> Frame:
    x, y, w, h = node["frame"]
    return float(x), float(y), float(w), float(h)


def meets(a: Frame, b: Frame) -> bool:
    """Whether two frames share any area."""
    return a[0] < b[0] + b[2] and b[0] < a[0] + a[2] and a[1] < b[1] + b[3] and b[1] < a[1] + a[3]


def inside(inner: Frame, outer: Frame) -> bool:
    return inner[0] >= outer[0] - 0.5 and inner[1] >= outer[1] - 0.5 and inner[0] + inner[2] <= outer[0] + outer[2] + 0.5 \
        and inner[1] + inner[3] <= outer[1] + outer[3] + 0.5


def bar_controls(tree: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """The title bar's controls: the search field, the window's buttons and the toolbar's, within the band at the window's
    top (a card's own search field, such as the details' Find members, is not one)."""
    top = frame_of(window_node(tree))[1]
    return [n for n in tree if n.get("frame") and n["frame"][2] > 0 and n["frame"][1] < top + BAND and (
        n.get("subrole") in BAR_SUBROLES or str(n.get("identifier") or "").startswith("fabric.toolbar"))]


BAND = 60
"""The title bar band's height from the window's top, in points: the toolbar is 52 pt tall."""


def window_node(tree: List[Dict[str, Any]]) -> Dict[str, Any]:
    return next(n for n in tree if n["role"] == "AXWindow" and n.get("frame"))


def placement_problems(tree: List[Dict[str, Any]], card: Dict[str, Any], what: str, own_field: bool = False) -> List[str]:
    """What is wrong with where `card` lies: a title bar control it meets, an edge of the window or of the title bar band
    it crosses."""
    problems = []
    window = frame_of(window_node(tree))
    box = frame_of(card)
    controls = bar_controls(tree)
    for control in controls:
        if own_field and control.get("subrole") == "AXSearchField":
            continue
        if meets(box, frame_of(control)):
            name = control.get("subrole") or control.get("identifier")
            problems.append(f"{what} {box} meets the title bar control {name} {frame_of(control)}")
    if not inside(box, window):
        problems.append(f"{what} {box} leaves the window {window}")
    if not own_field and controls:
        band = max(frame_of(c)[1] + frame_of(c)[3] for c in controls)
        if box[1] < band - 0.5:
            problems.append(f"{what} starts at y {box[1]:.1f}, above the title bar controls' bottom {band:.1f}")
    return problems


def menu_rows(tree: List[Dict[str, Any]], card: Dict[str, Any]) -> List[Dict[str, Any]]:
    prefix = card["path"] + "/"
    return [n for n in tree if n["role"] == "AXMenuItem" and n["path"].startswith(prefix) and n["path"].count("/") == prefix.count("/")]


def whole(row_node: Dict[str, Any], card: Dict[str, Any], height: float) -> bool:
    box = frame_of(row_node)
    return box[3] >= height - 0.5 and inside(box, frame_of(card))


class Picture:
    """A window's own picture: 32-bit BGRA rows read from the BMP the copy writes (`App.in_app_picture`), as K7 reads it."""

    def __init__(self, path: Path, window: Frame):
        data = path.read_bytes()
        if data[:2] != b"BM":
            raise Fail(f"{path} is not a BMP")
        offset = struct.unpack_from("<I", data, 10)[0]
        self.width, height = struct.unpack_from("<ii", data, 18)
        if struct.unpack_from("<H", data, 28)[0] != 32:
            raise Fail(f"{path}: only 32-bit BGRA pictures are read")
        self.top_down = height < 0
        self.height = abs(height)
        self.pixels = memoryview(data)[offset:]
        self.scale = self.width / window[2]

    def pixel(self, x: int, y: int) -> Tuple[int, int, int]:
        row_index = y if self.top_down else self.height - 1 - y
        at = (row_index * self.width + x) * 4
        b, g, r = self.pixels[at:at + 3]
        return r, g, b

    def box(self, frame: Frame) -> Tuple[int, int, int, int]:
        x0, y0 = max(int(frame[0] * self.scale), 0), max(int(frame[1] * self.scale), 0)
        x1 = min(int((frame[0] + frame[2]) * self.scale), self.width)
        y1 = min(int((frame[1] + frame[3]) * self.scale), self.height)
        return x0, y0, x1, y1

    def commonest(self, frame: Frame) -> Tuple[int, int, int]:
        """The commonest colour inside `frame` (window points): its background."""
        x0, y0, x1, y1 = self.box(frame)
        counts: Dict[Tuple[int, int, int], int] = {}
        for y in range(y0, y1, 2):
            for x in range(x0, x1, 2):
                colour = self.pixel(x, y)
                counts[colour] = counts.get(colour, 0) + 1
        return max(counts, key=lambda c: counts[c]) if counts else (0, 0, 0)

    def peak(self, frame: Frame, base: Tuple[int, int, int]) -> int:
        """The strongest ink inside `frame`: the largest distance of a pixel from `base`."""
        x0, y0, x1, y1 = self.box(frame)
        return max((max(abs(a - b) for a, b in zip(self.pixel(x, y), base)) for y in range(y0, y1) for x in range(x0, x1)),
                   default=0)

    def longest_run(self, x: float, top: float, bottom: float, base: Tuple[int, int, int]) -> float:
        """The longest unbroken run, in points, of pixels that differ from `base` by more than 12 down the column at `x`
        between `top` and `bottom` (window points): the scroller knob's length where the column crosses it."""
        column = int(x * self.scale)
        longest = run = 0
        for y in range(max(int(top * self.scale), 0), min(int(bottom * self.scale), self.height)):
            if max(abs(a - b) for a, b in zip(self.pixel(column, y), base)) > 12:
                run += 1
                longest = max(longest, run)
            else:
                run = 0
        return longest / self.scale


FADE = 20  # the fade's height at a scrolling edge (AppKitMenuCardSurface.scrollFade)


def sign_problems(app: kit.App, card_path: str, what: str, more: str, name: str) -> List[str]:
    """Whether the menu card at `card_path`, scrolled so that rows lie beyond its `more` edge ("top" or "bottom") only,
    says so in the window's own picture: a scroller knob at least 20 pt long down its trailing edge; at the edge with
    more, where a row's words lie under the 20 pt fade, their strongest ink in the part under the fade is under 0.75 of
    the same part of the card's other rows (the fade over the card's own fill, or over a separator, cannot be seen and
    is not judged); at the other edge, the row there is not faded (at least 0.85)."""
    tree = app.tree()
    window = frame_of(window_node(tree))
    card = next((n for n in tree if n["path"] == card_path), None)
    if card is None:
        return [f"{what}: the card went before its picture was taken"]
    rows = menu_rows(tree, card)
    height = max((frame_of(r)[3] for r in rows), default=0)
    shown = [r for r in rows if whole(r, card, height)]
    if len(shown) < 4:
        return [f"{what}: {len(shown)} whole rows, too few to compare"]
    picture = Picture(Path(str(app.in_app_picture(name, what)["path"])), window)
    cx, cy, cw, ch = frame_of(card)
    left, top = cx - window[0], cy - window[1]
    fill = picture.commonest((left + 8, top + 8, cw - 40, ch - 16))
    problems = []
    knob = picture.longest_run(left + cw - 6, top + 4, top + ch - 4, fill)
    if knob < 20:
        problems.append(f"{what}: no scroller knob down its trailing edge (the longest mark there is {knob:.0f} pt)")

    def band_peak(node: Dict[str, Any], upper: bool) -> int:
        x, y, w, h = frame_of(node)
        x, y = x - window[0], y - window[1]
        words = (x + 48, y, max(w - 48 - 90, 10), h)
        base = picture.commonest(words)
        part = (words[0], y + 2, words[2], 12) if upper else (words[0], y + h - 14, words[2], 12)
        return picture.peak(part, base)

    first, last = shown[0], shown[-1]
    upper_peaks = [band_peak(r, True) for r in shown[1:-1]]
    lower_peaks = [band_peak(r, False) for r in shown[1:-1]]
    upper, lower = statistics.median(upper_peaks), statistics.median(lower_peaks)
    under_top = frame_of(first)[1] - cy < FADE - 6
    under_bottom = cy + ch - (frame_of(last)[1] + frame_of(last)[3]) < FADE - 14
    top_ratio = band_peak(first, True) / upper if upper else 1.0
    bottom_ratio = band_peak(last, False) / lower if lower else 1.0
    if more == "top":
        if under_top and top_ratio >= 0.75:
            problems.append(f"{what}: the top edge has more rows beyond it, but the row under its fade is not faded ({top_ratio:.2f})")
        if bottom_ratio < 0.85:
            problems.append(f"{what}: the bottom edge, with nothing beyond it, is faded ({bottom_ratio:.2f})")
    else:
        if under_bottom and bottom_ratio >= 0.75:
            problems.append(f"{what}: the bottom edge has more rows beyond it, but the row under its fade is not faded "
                            f"({bottom_ratio:.2f})")
        if top_ratio < 0.85:
            problems.append(f"{what}: the top edge, with nothing beyond it, is faded ({top_ratio:.2f})")
    app.row.note(f"{what}: knob {knob:.0f} pt; top row {top_ratio:.2f}{' under the fade' if under_top else ''}, bottom row "
                 f"{bottom_ratio:.2f}{' under the fade' if under_bottom else ''}")
    return problems


PICTURES = os.environ.get("K23_PICTURES", "")


def capture(t: Row, app: kit.App, name: str) -> None:
    """With K23_PICTURES set, the copy's window as it draws itself now (`App.in_app_picture`: no screen capture, no
    front), saved there as `name`.png."""
    if not PICTURES:
        return
    answer = app.in_app_picture(f"k23-{name}", f"the window for {name}")
    target = Path(PICTURES) / f"{name}.png"
    subprocess.run(["/usr/bin/sips", "-s", "format", "png", str(answer["path"]), "--out", str(target)], capture_output=True, check=False)
    t.note(f"picture {target}")


def row_problems(t: Row, app: kit.App, card_path: str, what: str) -> List[str]:
    """The menu card's first row whole as it opens, and the last of the rows it does not show whole as it opens (below
    a pinned final row, such as Seen By's Show All) whole after the card is scrolled to its end."""
    tree = app.tree()
    card = next((n for n in tree if n["path"] == card_path), None)
    if card is None:
        return [f"{what}: the card went before its rows were read"]
    rows = menu_rows(tree, card)
    if not rows:
        return [f"{what}: the card lists no rows"]
    height = max(frame_of(r)[3] for r in rows)
    problems = []
    if not whole(rows[0], card, height):
        problems.append(f"{what}: the first row “{kit.name_of(rows[0])}” {frame_of(rows[0])} is not whole as the card opens")
    hidden = [r for r in rows if not whole(r, card, height)]
    if hidden:
        last_name = kit.name_of(hidden[-1])
        app.scroll(f"path={card_path}", by=80, times=20)
        time.sleep(0.6)
        tree = app.tree()
        card = next((n for n in tree if n["path"] == card_path), card)
        last = next((n for n in menu_rows(tree, card) if kit.name_of(n) == last_name), None)
        if last is None or not whole(last, card, height):
            problems.append(f"{what}: the last row “{last_name}” {frame_of(last) if last else 'gone'} cannot be scrolled whole into "
                            f"the card {frame_of(card)}")
        else:
            t.note(f"{what}: the last row “{last_name}” shows whole after scrolling")
    return problems


@row("K23", "Every card inside the window stays below the title bar, inside the window, and shows each row", unlocked=True)
def k23(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    readers = [server.register(f"reader{i:02d}") for i in range(25)]
    for i, person in enumerate(readers):
        person.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(person.user_id)}/displayname", {"displayname": f"Reader {i + 1}"})
    room = alice.create_room(ROOM, invite=[p.user_id for p in readers])
    for person in readers:
        person.join(room)
    for i in range(11):
        alice.send_text(room, f"card message {i + 1:02d}: the agenda for the spacing review")
    readers[0].send_text(room, "card message 12: a reader's note on the agenda")
    last = alice.send_text(room, "card message 13: the last one, read by everyone")
    for person in readers:
        person.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(last)}", {})
    light = os.environ.get("K23_APPEARANCE", "") == "light"
    app = t.launch(agent=False, arguments=["-NSRequiresAquaSystemAppearance", "YES"] if light else None)
    steps.sign_in(t, app, server, alice)
    steps.wait_shows_anywhere(t, app, ROOM, 60)
    app.select(f"role=AXCell;label={ROOM}")
    steps.wait_open(t, app, ROOM, 30)
    steps.wait_transcript_shows(t, app, ROOM, "the last one, read by everyone", 30)
    problems: List[str] = []
    not_run: List[str] = []
    for size in ((620, 428), (1200, 800)):
        t.note(app.resize(*size))
        time.sleep(1.2)
        problems += cards_at(t, app, f"{size[0]}x{size[1]}", not_run)
        problems += sheets_at(t, app, f"{size[0]}x{size[1]}")
    t.note(app.resize(760, 480))
    time.sleep(1.2)
    problems += foot_details(t, app, "760x480")
    t.check(not problems, "every card stays below the title bar, inside the window, with each row reachable"
            + ("" if not problems else ": " + "; ".join(problems)))
    if not_run:
        raise kit.Skip(f"{'; '.join(not_run)}; the parts that ran passed")


def seen(node: Dict[str, Any]) -> str:
    """An element as the steps compare windows before and after a press: its place, role and name (a place alone is a
    position, which a new sheet can take over from an element that was there before)."""
    return f"{node['path']}|{node['role']}|{kit.name_of(node)}"


def new_card(app: kit.App, before: set, what: str) -> Optional[Dict[str, Any]]:
    """The largest element that appeared since `before` (paths) in the main window, smaller than the window: a sheet,
    picker or card drawn in the window. Elements of other windows (system sheets, popovers) are macOS's."""
    tree = app.tree()
    window = frame_of(window_node(tree))
    area = window[2] * window[3]
    found = [n for n in tree if seen(n) not in before and n["path"].startswith("w0/") and n.get("frame")
             and n["role"] in ("AXGroup", "AXSheet", "AXDialog", "AXScrollArea") and 15000 <= n["frame"][2] * n["frame"][3] < area * 0.95]
    return max(found, key=lambda n: n["frame"][2] * n["frame"][3]) if found else None


def escape_all(app: kit.App) -> None:
    """Closes what the steps opened: a sheet by its Cancel or Close button (keys sent to the window do not reach an in-window
    sheet's own responder), then Escape for cards and menus."""
    for _ in range(3):
        cancel = next((n for n in app.tree() if n["role"] == "AXButton" and kit.name_of(n) in ("Cancel", "Close") and n.get("frame")), None)
        if cancel is not None:
            app.ax("action", f"path={cancel['path']}", "AXPress", check=False)
            time.sleep(0.5)
            continue
        app.ax("keys", "role=AXWindow", "escape", check=False, backend=backends.IN_APP)
    time.sleep(0.5)


def sheets_at(t: Row, app: kit.App, size: str) -> List[str]:
    """The in-window sheets (Report Message, Forward, the conversation's details and its Edit topic) and the sticker
    picker: each lies inside the window, below the title bar controls, and meets none of them."""
    problems: List[str] = []

    def judge(card: Optional[Dict[str, Any]], what: str) -> None:
        if card is None:
            problems.append(f"{size} {what}: it did not open")
            return
        problems.extend(placement_problems(app.tree(), card, f"{size} {what}"))
        t.note(f"{size} {what}: {frame_of(card)} {card['role']} {card['path']} “{kit.name_of(card)[:50]}”")

    def paths() -> set:
        return {seen(n) for n in app.tree()}

    def message(words: str) -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if n["role"] == "AXCell" and words in (n.get("description") or "")
                     and not (n.get("description") or "").startswith(ROOM) and n.get("frame")), None)

    def menu_item(words: str, prefix: str) -> Optional[Dict[str, Any]]:
        kit.act_on_message(app, f"Show Menu on “{words}”", lambda: message(words),
                           lambda query, _: app.ax("action", query, "AXShowMenu", check=False), read_back=True)
        time.sleep(1.0)
        return next((n for n in app.tree() if n["role"] == "AXMenuItem" and kit.name_of(n).startswith(prefix)), None)

    for words, prefix, what in (("a reader's note", "Report", "Report Message sheet"),
                                ("the last one, read by everyone", "Forward", "Forward sheet")):
        item = menu_item(words, prefix)
        if item is None:
            problems.append(f"{size} {what}: the message's menu has no {prefix} row")
            escape_all(app)
            continue
        before = paths()
        pressed = app.ax("action", f"path={item['path']}", "AXPress", check=False)
        time.sleep(1.5)
        card = new_card(app, before, what)
        if card is None and pressed.returncode != 0:
            problems.append(f"{size} {what}: pressing “{kit.name_of(item)}” failed ({pressed.stderr.strip()[:120]})")
        else:
            if card is None:
                fresh = [(n["role"], kit.name_of(n)[:30], n["path"]) for n in app.tree() if seen(n) not in before and n.get("frame")]
                t.note(f"{size} {what}: after pressing “{kit.name_of(item)}” the windows gained {fresh[:10]}")
            judge(card, what)
        escape_all(app)
    before = paths()
    # The header's members button opens the conversation's details, as row B24 opens them.
    app.ax("action", "role=AXButton;label=members", "AXPress", check=False)
    time.sleep(1.5)
    details = next((n for n in app.tree() if n["role"] == "AXGroup" and kit.name_of(n) == "Conversation Details" and n.get("frame")), None) \
        or new_card(app, before, "details")
    judge(details, "conversation details")
    settings = next((n for n in app.tree() if n["role"] in ("AXRadioButton", "AXButton", "AXTab") and kit.name_of(n) == "Settings"
                     and details is not None and n["path"].startswith(details["path"] + "/")), None)
    if settings is not None:
        app.press(f"path={settings['path']}")
        time.sleep(1.0)
        tree = app.tree()
        # The Topic row is a group named "Topic"; its Edit button is the first Edit after it.
        start = next((i for i, n in enumerate(tree) if n["role"] in ("AXGroup", "AXStaticText") and kit.name_of(n) == "Topic"), None)
        edit = next((n for n in tree[start:] if n["role"] == "AXButton" and kit.name_of(n) == "Edit" and n.get("frame")), None) \
            if start is not None else None
        if edit is None:
            inside = [n for n in tree if details is not None and n["path"].startswith(details["path"] + "/")]
            texts = [f"{n['role'][2:]} {kit.name_of(n)[:24]}" for n in inside if n.get("frame")][:30]
            problems.append(f"{size} Edit topic sheet: the details offer no Edit beside Topic (they show {texts})")
        else:
            before = paths()
            app.press(f"path={edit['path']}")
            time.sleep(1.2)
            judge(new_card(app, before, "Edit topic"), "Edit topic sheet")
    else:
        tabs = [kit.name_of(n) for n in app.tree() if n["role"] in ("AXRadioButton", "AXTab")]
        problems.append(f"{size} Edit topic sheet: the details show no Settings tab (tabs: {tabs[:8]})")
    escape_all(app)
    escape_all(app)
    try:
        app.in_app_menu("role=AXButton;exact=Attach", "Stickers", "the composer's Add menu")
        time.sleep(1.5)
        sticker = next((n for n in app.tree() if n.get("identifier") == "fabric.sticker-picker" and n.get("frame")), None)
        judge(sticker, "sticker picker")
    except (Fail, kit.SetupError) as failure:
        problems.append(f"{size} sticker picker: it did not open ({str(failure)[:160]})")
    escape_all(app)
    return problems


def foot_details(t: Row, app: kit.App, size: str) -> List[str]:
    """The list pane's foot shows one notice and "N more…" in a short window; its details card lies inside the window
    and below the title bar controls. A foot with every notice drawn offers no details, which the row says."""
    tree = app.tree()
    labelled = [n for n in tree if re.fullmatch(r"\d+ more…?", kit.name_of(n)) and n.get("frame")]
    if not labelled:
        t.note(f"{size}: the foot shows every notice, so it offers no details card")
        return []
    label = labelled[0]["path"]
    pressable = [n for n in tree if "AXPress" in (n.get("actions") or []) and n.get("frame")]
    # The labelled element itself, else the first pressable inside it, else the nearest pressable around it.
    more = next((n for n in pressable if n["path"] == label), None) \
        or next((n for n in pressable if n["path"].startswith(label + "/")), None) \
        or max((n for n in pressable if label.startswith(n["path"] + "/")), key=lambda n: len(n["path"]), default=None)
    if more is None:
        return [f"{size} the foot's details card: “{kit.name_of(labelled[0])}” offers no press"]
    before = {seen(n) for n in tree}
    pressed = app.ax("action", f"path={more['path']}", "AXPress", check=False)
    if pressed.returncode != 0:
        return [f"{size} the foot's details card: pressing “{kit.name_of(more)}” failed ({pressed.stderr.strip()[:120]})"]
    time.sleep(1.2)
    card = next((n for n in app.tree() if seen(n) not in before and kit.name_of(n).endswith(" lines") and n.get("frame")), None) \
        or new_card(app, before, "the foot's details")
    if card is None:
        return [f"{size} the foot's details card: it did not open from “{kit.name_of(more)}”"]
    t.note(f"{size} the foot's details card: {frame_of(card)} {card['role']} {card['path']} “{kit.name_of(card)[:50]}”")
    problems = placement_problems(app.tree(), card, f"{size} the foot's details card")
    escape_all(app)
    return problems


def cards_at(t: Row, app: kit.App, size: str, not_run: List[str]) -> List[str]:
    problems: List[str] = []

    def escape() -> None:
        for _ in range(3):
            app.ax("keys", "role=AXWindow", "escape", check=False, backend=backends.IN_APP)
        time.sleep(0.5)

    def shown_messages() -> List[Dict[str, Any]]:
        tree = app.tree()
        window = frame_of(window_node(tree))
        cells = [n for n in tree if n["role"] == "AXCell" and "card message" in (n.get("description") or "")
                 and not (n.get("description") or "").startswith(ROOM) and n.get("frame")
                 and window[1] < n["frame"][1] + n["frame"][3] / 2 < window[1] + window[3]]
        return sorted(cells, key=lambda n: n["frame"][1])

    def menu_cards() -> List[Dict[str, Any]]:
        return [n for n in app.tree() if n.get("identifier") == "fabric.menu-card" and n.get("frame")]

    def open_menu(which: str) -> Optional[Dict[str, Any]]:
        def find() -> Optional[Dict[str, Any]]:
            cells = shown_messages()
            return (cells[0] if which == "top" else cells[-1]) if cells else None
        kit.act_on_message(app, f"Show Menu on the {which} message", find,
                           lambda query, _: app.ax("action", query, "AXShowMenu", check=False), read_back=True)
        time.sleep(1.0)
        cards = menu_cards()
        return cards[0] if cards else None

    def item(prefix: str) -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if n["role"] == "AXMenuItem" and kit.name_of(n).startswith(prefix)), None)

    def judge(card: Optional[Dict[str, Any]], what: str, rows: bool = True, own_field: bool = False) -> None:
        if card is None:
            problems.append(f"{size} {what}: it did not open")
            return
        tree = app.tree()
        problems.extend(placement_problems(tree, card, f"{size} {what}", own_field))
        if rows:
            problems.extend(row_problems(t, app, card["path"], f"{size} {what}"))
        t.note(f"{size} {what}: {frame_of(card)}")

    def close_by_click() -> None:
        """Closes an open menu as a person does, with a real click outside it: on the words of the last message shown,
        150 pt in from its leading edge, left of any card (the card reads Escape through its event monitor, which the
        in-app driver's keys, handed straight to a view, never reach)."""
        if not menu_cards():
            return
        before = [frame_of(c) for c in menu_cards()]

        def last() -> Optional[Dict[str, Any]]:
            shown = shown_messages()
            return shown[-1] if shown else None
        kit.act_on_message(app, "click outside the menu, on the last message's words", last,
                           lambda query, node: app.click(query, at=(150, frame_of(node)[3] / 2), real_pointer=True))
        time.sleep(0.8)
        after = [(c["path"], frame_of(c)) for c in menu_cards()]
        if after:
            t.note(f"a click on the last message's words left the menu cards {after} (before: {before})")

    def click_more(which: str) -> None:
        """A real click on the ⋯ of the `which` message's hover bar; the menu must sit at that button."""
        what = f"{size} More menu of the {which} message, opened by a click on its ⋯"
        cells = shown_messages()
        if not cells:
            problems.append(f"{what}: no message is shown")
            return
        cell = cells[0] if which == "top" else cells[-1]
        close_by_click()
        if menu_cards():
            problems.append(f"{what}: a menu from the step before stays open after a click outside it")
            return
        # Away over the message box first: a "label=" query of the room's name also matches its messages.
        field = next((n for n in app.tree() if str(n.get("placeholder") or "").startswith("Message") and n.get("frame")), None)
        if field is not None:
            try:
                app.hover(f"path={field['path']}", real_pointer=True)
            except Fail as failure:  # the box's element comes and goes; this move only makes the next one an entry
                t.note(f"{what}: the pointer did not go to the message box first: {str(failure)[:120]}")
            time.sleep(0.5)
        def find_cell() -> Optional[Dict[str, Any]]:
            shown = shown_messages()
            return (shown[0] if which == "top" else shown[-1]) if shown else None
        # The moves the copy has taken off its queue so far (`SuiteClicks`), so the step can tell a move that never reached
        # the app from a message that showed no bar (the owner's report: some messages get no bar; lead 11-27 18:39).
        moves_before = (app.received_clicks() or {}).get("moved")
        # Found again before each try: a tooltip window that comes or goes between the read and the move renumbers the
        # windows, so the path just read names no element (1125-191659-73a2: w1/… after the top message's tooltip left).
        for attempt in range(3):
            try:
                kit.act_on_message(app, f"rest the pointer on the {which} message", find_cell,
                                   lambda query, _: app.hover(query, real_pointer=True))
                break
            except Fail as failure:
                if "no element matches" not in str(failure) or attempt == 2:
                    raise
                time.sleep(0.4)
        cell = find_cell() or cell
        middle = frame_of(cell)[1] + frame_of(cell)[3] / 2

        def more_button() -> Optional[Dict[str, Any]]:
            buttons = [n for n in app.tree() if n["role"] == "AXButton" and kit.name_of(n).lower() == "more actions" and n.get("frame") and frame_of(n)[2] > 0]
            return min(buttons, key=lambda n: abs(frame_of(n)[1] + frame_of(n)[3] / 2 - middle)) if buttons else None
        deadline = time.time() + 10
        button = more_button()
        while button is None and time.time() < deadline:
            time.sleep(0.5)
            button = more_button()
        if button is None:
            arrival = move_arrival(app, moves_before, frame_of(cell))
            if arrival.startswith("NOT reached"):
                raise kit.SetupError(f"{what}: the real pointer's move to the message did not reach the app as sent: {arrival}")
            tree = app.tree()
            named = sorted({kit.name_of(n) for n in tree if n["role"] in ("AXButton", "AXCell", "AXRadioButton")})[:40]
            # What lies across the message's middle, so a run without the bar says where the pointer rested and what is there.
            across = [(n["role"], kit.name_of(n)[:40], [round(v) for v in n["frame"]]) for n in tree if n.get("frame")
                      and n["frame"][1] <= middle <= n["frame"][1] + n["frame"][3] and n["frame"][2] < 900][:12]
            problems.append(f"{what}: hovering the message shows no More actions button; the message {frame_of(cell)}, the "
                            f"window {frame_of(window_node(tree))}, across its middle {across} (buttons: {named}); the move {arrival}; "
                            f"the app's hover: {hover_state(app)}")
            return
        t.note(f"{what}: the bar's More actions at {frame_of(button)}; the move {move_arrival(app, moves_before, frame_of(cell))}")
        # The button is found again just before each try: a tooltip window that comes or goes renumbers the windows.
        for attempt in range(3):
            try:
                app.click(f"path={button['path']}", real_pointer=True)
                break
            except Fail as failure:
                if "no element matches" not in str(failure) or attempt == 2:
                    raise
                time.sleep(0.4)
                button = more_button() or button
        time.sleep(1.0)
        cards = menu_cards()
        if not cards:
            problems.append(f"{what}: the click opened no menu")
            return
        card, at = frame_of(cards[0]), frame_of(button)
        tree = app.tree()
        bars = [frame_of(n) for n in tree if n["role"] == "AXToolbar" and n.get("frame") and frame_of(n)[2] > 0
                and frame_of(n)[0] - 0.5 <= at[0] and at[0] + at[2] <= frame_of(n)[0] + frame_of(n)[2] + 0.5
                and frame_of(n)[1] - 0.5 <= at[1] and at[1] + at[3] <= frame_of(n)[1] + frame_of(n)[3] + 0.5]
        if not bars:
            problems.append(f"{what}: the hover bar is gone while its menu shows")
        else:
            # Clear of the bar (the owner's decision of 2026-11-24): the card's trailing edge at the ⋯'s, its top 4 pt under
            # the bar's bottom, or near the window's foot its bottom 4 pt above the bar's top; the bar whole beside it.
            bar = bars[0]
            trailing = abs(card[0] + card[2] - (at[0] + at[2])) <= 3
            below = abs(card[1] - (bar[1] + bar[3]) - 4) <= 2
            above = abs(bar[1] - (card[1] + card[3]) - 4) <= 2
            if not (trailing and (below or above)) or meets(card, bar):
                problems.append(f"{what}: the menu {card} is not clear of its bar {bar} (its trailing edge at the ⋯'s "
                                f"{at}, 4 pt under or over the bar)")
        judge(cards[0], what)
        t.note(f"{what}: button {at}")

    shown = shown_messages()
    if not shown:
        return [f"{size}: no message of {ROOM} is shown"]
    tag = "" if size.startswith("620") else "-" + size
    if size.startswith("1200"):
        # The hover bar answers the pointer only in the key window (B49), so the copy comes forward for these two clicks.
        try:
            front = notify.raise_app(app.pid)
        except kit.MayNotComeForward as refusal:
            not_run.append(f"{size}: the clicks on ⋯ (the hover bar answers the pointer only in the key window): {refusal}")
            t.note(f"[the clicks on ⋯] {refusal}")
            front = None
        if front is not None:
            try:
                click_more("top")
                capture(t, app, "after-2a-click-1200x800")
                close_by_click()
                click_more("last")
                close_by_click()
            finally:
                notify.give_back(front)
    top_card = open_menu("top")
    capture(t, app, f"after-2a{tag}")
    if top_card is not None and size.startswith("620"):
        problems.extend(sign_problems(app, top_card["path"], f"{size} More menu of the topmost message as it opens", "bottom",
                                      "k23-fade-start"))
    judge(top_card, "More menu of the topmost message")
    if top_card is not None and size.startswith("620"):
        problems.extend(sign_problems(app, top_card["path"], f"{size} More menu of the topmost message at its end", "top",
                                      "k23-fade-end"))
    escape()
    judge(open_menu("last"), "More menu of the last message")
    capture(t, app, f"after-2b{tag}")
    seen = item("Seen by")
    if seen is None:
        problems.append(f"{size}: the last message's menu has no Seen by row")
    else:
        app.press(f"path={seen['path']}")
        time.sleep(1.2)
        cards = menu_cards()
        back = item("Back")
        if len(cards) > 1:
            judge(cards[-1], "Seen By list")
        elif cards and back is not None:
            judge(cards[0], "Seen By list, in the menu's place")
            tree = app.tree()
            card = next((n for n in tree if n["path"] == cards[0]["path"]), cards[0])
            rows = menu_rows(tree, card)
            height = max((frame_of(r)[3] for r in rows), default=0)
            back = next((r for r in rows if kit.name_of(r) == "Back"), None)
            if back is None or not whole(back, card, height):
                problems.append(f"{size} Seen By list, in the menu's place: the Back row {frame_of(back) if back else 'gone'} "
                                f"is not whole at the card's top after the list was scrolled to its end")
            elif frame_of(back)[1] > frame_of(card)[1] + 12:
                problems.append(f"{size} Seen By list, in the menu's place: the Back row {frame_of(back)} is not at the card's "
                                f"top {frame_of(card)}")
        else:
            problems.append(f"{size} Seen By list: it opened neither beside the menu nor in its place under a Back row")
        capture(t, app, f"after-7{tag}")
    escape()
    open_menu("top")
    react = item("Add reaction")
    if react is not None:
        app.press(f"path={react['path']}")
        time.sleep(1.2)
    picker = next((n for n in app.tree() if n.get("identifier") == "fabric.emoji-picker" and n.get("frame")), None)
    judge(picker, "reaction picker", rows=False)
    escape()
    open_menu("last")
    delete = item("Delete message")
    if delete is not None:
        app.press(f"path={delete['path']}")
        time.sleep(1.2)
    modal = next((n for n in app.tree() if n.get("identifier") == "fabric.delete-modal" and n.get("frame")), None)
    judge(modal, "Delete Message modal", rows=False)
    escape()
    app.ax("focus", "subrole=AXSearchField")
    app.set("subrole=AXSearchField", "card")
    time.sleep(1.2)
    panel = next((n for n in app.tree() if n.get("identifier") == "fabric.part.search-suggestions" and n.get("frame")), None)
    judge(panel, "search suggestions", rows=False, own_field=True)
    escape()
    try:
        h.open_results(t, app, "card")
    except Fail as failure:
        problems.append(f"{size}: the results page did not open: {failure}")
    time.sleep(1.5)
    chip = next((n for n in app.tree() if n["role"] in ("AXButton", "AXMenuButton", "AXPopUpButton") and kit.name_of(n).startswith("From")
                 and n.get("frame")), None)
    if chip is None:
        problems.append(f"{size}: the results page shows no From filter")
    else:
        before = {n["path"] for n in app.tree() if n["role"] == "AXGroup"}
        app.press(f"path={chip['path']}")
        time.sleep(1.2)
        popover = next((n for n in app.tree() if n["role"] == "AXGroup" and n["path"] not in before and n.get("frame")
                        and kit.name_of(n).startswith("From")), None)
        judge(popover, "From popover", rows=False)
    escape()
    for _ in range(3):
        if h.results(app) is None:
            break
        app.ax("press", "role=AXButton;id=fabric.toolbar.back", check=False)
        time.sleep(1.0)
    return problems
