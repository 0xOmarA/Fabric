"""K29: a conversation switch is whole at every frame (the owner's reports of 2026-11-24: "look at how the dates just jump
around when I go from one channel to another", then the same in the build with the first fix; DECISIONS "Motion").

The row seeds four rooms with today's messages from bob, one to five lines long each (rows whose height is estimated
until their text is typeset): "Dates long" (two hundred and fifty, more than one window holds), which opens at its newest; "Dates
unread" (alice's own message, then thirty of bob's), which opens at its first unread under the New line; "Dates few
unread" (forty read, alice's own, then three unread at its end: a landing the end limits); and "Dates
middle" (sixty), which alice reads in the middle of its history (two pages up from its newest, through the scroll bar's
page area, as a click above the knob does) before she leaves it, so it reopens where she read. At 1200 x 800 she switches
among the four in both directions, by choosing the row in the list (as the keyboard does, `select`) and by pressing it,
while the app reads its window at every tick of its 60 Hz timer (`axdrive rows-record`: the transcript's rows, the
list's conversation rows with their selected look, every date pill with its words, frame, opacity and whether an
animation runs on it, and whether the transcript's scroller is drawn; under the picture the window lays over the pane
while it switches, the rows of that picture). Every frame is judged from the press (`kit.one_change`): until the frame
that changes, each is the frame before the press; from it on, each is the last frame, its rows, dates and scroller in
points. It also fails when, in a frame, the list's selected row is not the conversation whose rows the pane shows, two
date pills share a line, or a date pill is drawn under full opacity or animating. Then, the owner's conversations (his
recording of build 69, a jump after the new conversation shows): "Dates long" is left far up, the copy closes, "History
unread" (eighty read, alice's own, sixty unread: its New line lies outside the twenty messages the first sync brings) and
"History long" are written, and the copy opens again with the background history sync on, each history page held 1.5 s
by a proxy, for four more switches judged the same way; each notes how many history pages were asked for during it and
where the pane rested before and after. Read only; nothing comes to the front.

    scripts/acceptance.sh --only K29 --instance <n>
"""

from __future__ import annotations

import re
import time
from http.server import BaseHTTPRequestHandler
from types import SimpleNamespace
from typing import Any, Dict, List, Tuple

import kit
import rows_b30 as b30
import rows_b7 as b7
import steps
from kit import Row, row
from rows_d8 import Proxy

LONG, UNREAD, MIDDLE, FEW = "Dates long", "Dates unread", "Dates middle", "Dates few unread"
# The second part's conversations, written while the app is closed, so they arrive with history still to fetch.
HISTORY_UNREAD, HISTORY_LONG = "History unread", "History long"
# How long the proxy holds each history page in the second part, so the history sync is still running at the switches.
PAGE_HOLD = 1.5


class SlowPages(Proxy):
    """Row D8's proxy between the app and its server; while `hold` is set it holds each `/messages` request that long
    before passing it on, so history pages keep arriving through the second part's switches."""

    hold = 0.0

    def handle(self, h: BaseHTTPRequestHandler) -> None:
        if self.hold and h.command == "GET" and "/messages" in h.path.split("?")[0]:
            time.sleep(self.hold)
        super().handle(h)

    def pages(self) -> int:
        """How many history pages the app has asked for so far."""
        with self.lock:
            return sum(1 for r in self.requests if r["method"] == "GET" and "/messages" in r["path"])
WORDS = "the agenda for the spacing review covers the header the sidebar rows the composer and every card in the window".split()


def body(name: str, number: int) -> str:
    """A message of one to five lines at 1200 wide, its length varying with its number: rows whose estimated height before
    their text is typeset differs from their typeset one."""
    count = 4 + (number * 37) % 90
    return f"{name} message {number:02d}: " + " ".join(WORDS[i % len(WORDS)] for i in range(count))
Pill = Tuple[str, Tuple[float, float, float, float], str, bool]


def pills(tick: Dict[str, Any]) -> List[Pill]:
    """The date pills a tick draws, top to bottom: words, frame, opacity, whether animating."""
    found: List[Pill] = []
    for entry in tick.get("rows", []):
        if entry.get("kind") != "datePill" or not entry.get("shown", True):
            continue
        parts = {str(p.get("name")): p.get("frame") for p in entry.get("parts", [])}
        frame = parts.get("pill") or entry.get("frame")
        opacity = next((name for name in parts if name.startswith("opacity ")), "opacity 100%")
        found.append((str(entry.get("label")), tuple(round(float(v), 1) for v in frame), opacity, "animating" in parts))
    return sorted(found, key=lambda p: p[1][1])


def selected(tick: Dict[str, Any]) -> List[str]:
    """The conversations the list draws selected in a tick."""
    rooms = []
    for entry in tick.get("rows", []):
        if entry.get("kind") == "listRow" and any(m.get("name") == "selected" for m in entry.get("marks", [])):
            rooms += [str(p.get("name"))[len("conversation "):] for p in entry.get("parts", []) if str(p.get("name")).startswith("conversation ")]
    return sorted(rooms)


def shown(tick: Dict[str, Any]) -> List[str]:
    """The conversations whose messages the pane draws in a tick."""
    return sorted({str(r.get("room")) for r in tick.get("rows", []) if r.get("room") and r.get("event") and r.get("shown", True)
                   and not r.get("thread")})


def shape(tick: Dict[str, Any]) -> Tuple[Any, ...]:
    """What a frame of the switch is judged by: the pane's message rows in points, its date pills, the scroller."""
    rows = tuple(sorted((str(r.get("event")), tuple(round(float(v)) for v in r.get("frame", [])))
                        for r in tick.get("rows", []) if r.get("room") and r.get("event") and r.get("shown", True) and not r.get("thread")))
    scroller = tuple(sorted(str(p.get("name")) for r in tick.get("rows", []) if r.get("kind") == "scroller" for p in r.get("parts", [])))
    return rows + tuple(("pill",) + pill for pill in pills(tick)) + tuple(("scroller", name) for name in scroller)


def judge(ticks: List[Dict[str, Any]], new: str, what: str) -> Tuple[List[str], str]:
    """Every frame of one switch to the room `new`."""
    problems, first = kit.one_change(ticks, shape, what)
    for tick in ticks:
        at = tick.get("at")
        if selected(tick) and shown(tick) and selected(tick) != shown(tick):
            problems.append(f"{what}: at {at} s the list selects {selected(tick)} while the pane shows {shown(tick)}")
            break
    for tick in ticks:
        drawn = pills(tick)
        for upper, lower in zip(drawn, drawn[1:]):
            if upper[1][1] + upper[1][3] > lower[1][1] + 0.5:
                problems.append(f"{what}: at {tick.get('at')} s two dates share a line: {upper[0]} and {lower[0]}")
        for pill in drawn:
            if pill[2] != "opacity 100%" or pill[3]:
                problems.append(f"{what}: at {tick.get('at')} s the date {pill[0]} is not at rest ({pill[2]}{', animating' if pill[3] else ''})")
    if not ticks or shown(ticks[-1]) != [new]:
        problems.append(f"{what}: the last frame does not show the conversation chosen")
    at = ticks[first].get("at") if first is not None else None
    return problems, f"{what}: {len(ticks)} frames, the change at {at} s, {len(pills(ticks[-1])) if ticks else 0} dates at the end"


def place(app: Any) -> str:
    """Where the pane rests, for the row's evidence: the first and last numbered message whose cell's middle lies in the
    window, by conversation, and whether the New line shows."""
    tree = app.tree()
    window = next((n["frame"] for n in tree if n["role"] == "AXWindow" and n.get("frame")), None)
    numbers: Dict[str, List[int]] = {}
    new_line = False
    for n in tree:
        frame = n.get("frame")
        if not frame or window is None or not window[1] < frame[1] + frame[3] / 2 < window[1] + window[3]:
            continue
        name = kit.name_of(n)
        if n["role"] in ("AXStaticText", "AXCell", "AXRow") and name.strip() in ("New", "New messages"):
            new_line = True
        if n["role"] == "AXCell":
            found = re.search(r"((?:Dates|History) [a-z ]+?) message (\d+)", name)
            if found:
                numbers.setdefault(found.group(1), []).append(int(found.group(2)))
    shown = "; ".join(f"{room} {min(seen)} to {max(seen)}" for room, seen in sorted(numbers.items())) or "no numbered message"
    return f"{shown}{', the New line shows' if new_line else ''}"


def switches(t: Row, app: Any, rooms: Dict[str, str], walk: List[Tuple[str, str]], proxy: Any) -> List[str]:
    """Each switch of `walk` (a conversation and how it is chosen: `select` as the keyboard does, `press`), recorded at
    every tick and judged; with `proxy`, how many history pages the app asked for during each one is noted."""
    problems: List[str] = []
    for target, how in walk:
        asked = proxy.pages() if proxy is not None else 0
        before = place(app) if proxy is not None else ""
        b30.record(app, "start")
        time.sleep(0.2)
        query = f"role=AXCell;label={target}"
        if how == "select":
            app.select(query)  # not a message: the conversation list's cell
        else:
            app.press(query)  # not a message: the conversation list's cell
        time.sleep(1.2)
        ticks = b30.record(app, "stop")
        found, account = judge(ticks, rooms[target], f"to {target} by {how}")
        pages = f", {proxy.pages() - asked} history pages asked for meanwhile" if proxy is not None else ""
        after = f"; before: {before}; after: {place(app)}" if proxy is not None else ""
        t.note(account + pages + after)
        problems += found
        time.sleep(0.5)
    return problems


@row("K29", "A conversation switch is whole at every frame", unlocked=True)
def k29(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    rooms = {}
    for name, count in ((LONG, 250), (UNREAD, 0), (MIDDLE, 60), (FEW, 40)):
        room = alice.create_room(name, invite=[bob.user_id])
        bob.join(room)
        for index in range(count):
            bob.send_text(room, body(name, index + 1))
        rooms[name] = room
    proxy = SlowPages(t, server.port, t.instance.port_base + 7)
    app = t.launch(agent=False)
    steps.sign_in(t, app, SimpleNamespace(url=proxy.url), alice)
    steps.wait_shows_anywhere(t, app, MIDDLE, 60)
    t.note(app.resize(1200, 800))
    time.sleep(1.0)
    # The unread conversation: alice's own message marks her place, then bob's thirty are unread.
    alice.send_text(rooms[UNREAD], f"{UNREAD} message 00 from alice")
    time.sleep(1.0)
    for index in range(30):
        bob.send_text(rooms[UNREAD], body(UNREAD, index + 1))
    # The few unread: alice's own message after forty read ones, then three of bob's, unread at the conversation's end.
    alice.send_text(rooms[FEW], f"{FEW} message 41 from alice")
    time.sleep(1.0)
    for index in range(3):
        bob.send_text(rooms[FEW], body(FEW, 42 + index))
    # The middle conversation, read two pages up from its newest, then left.
    app.select(f"role=AXCell;label={MIDDLE}")  # not a message: the conversation list's cell
    steps.wait_open(t, app, MIDDLE, 30)
    steps.wait_transcript_shows(t, app, MIDDLE, f"{MIDDLE} message 60", 30)
    b7.page_up(app, 2)
    time.sleep(1.0)
    app.select(f"role=AXCell;label={LONG}")  # not a message: the conversation list's cell
    steps.wait_open(t, app, LONG, 30)
    steps.wait_transcript_shows(t, app, LONG, f"{LONG} message 250", 30)
    time.sleep(1.0)
    problems: List[str] = []
    walk = [(UNREAD, "select"), (MIDDLE, "press"), (FEW, "select"), (LONG, "select"), (MIDDLE, "select"), (UNREAD, "press"),
            (FEW, "press"), (LONG, "press")]
    problems += switches(t, app, rooms, walk, None)
    # The second part, the owner's conversations (his recording of build 69): history still arriving in the background
    # and an unread place. "Dates long" is left far up its history; the app closes; two conversations are written while
    # it is closed ("History unread": eighty of bob's, alice's own, then sixty of bob's unread, so its New line lies in
    # history the app has not fetched; "History long": three hundred); the app opens again with the history sync on, each
    # page held PAGE_HOLD seconds, and the switches start at once, the first from "Dates long" far up.
    app.quit()
    for name, count in ((HISTORY_UNREAD, 0), (HISTORY_LONG, 300)):
        room = alice.create_room(name, invite=[bob.user_id])
        bob.join(room)
        for index in range(count):
            bob.send_text(room, body(name, index + 1))
        rooms[name] = room
    for index in range(80):
        bob.send_text(rooms[HISTORY_UNREAD], body(HISTORY_UNREAD, index + 1))
    alice.send_text(rooms[HISTORY_UNREAD], f"{HISTORY_UNREAD} message 81 from alice")
    time.sleep(1.0)
    for index in range(60):
        bob.send_text(rooms[HISTORY_UNREAD], body(HISTORY_UNREAD, 82 + index))
    proxy.hold = PAGE_HOLD
    app = t.launch(agent=False, extra_env={"FABRIC_SUITE_HISTORY_FETCH": "on"})
    steps.wait_shows_anywhere(t, app, HISTORY_UNREAD, 60)
    t.note(app.resize(1200, 800))
    t.note(f"the history sync: {'its share shows' if any('Syncing history' in w for w in app.texts()) else 'no share shows'}, "
           f"{proxy.pages()} history pages asked for so far")
    # The copy reopens "Dates long" at its newest: it is scrolled eight pages up again, so the first switch leaves a
    # conversation far up its history.
    app.select(f"role=AXCell;label={LONG}")  # not a message: the conversation list's cell
    steps.wait_open(t, app, LONG, 30)
    b7.page_up(app, 8)
    time.sleep(1.0)
    walk = [(HISTORY_UNREAD, "select"), (HISTORY_LONG, "press"), (UNREAD, "select"), (HISTORY_UNREAD, "press")]
    problems += switches(t, app, rooms, walk, proxy)
    t.check(not problems, "every switch shows the conversation chosen in one frame, whole, and nothing moves after it"
            + ("" if not problems else ": " + "; ".join(problems[:12])))
