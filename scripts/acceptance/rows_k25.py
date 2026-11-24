"""K25: a conversation's tabs work as tabs (the owner's report of 2026-11-24: "the entire top bar just disappears, almost
like it's a completely different window... This is a tab. It should function like a tab"; the critic's C-439).

The row signs alice in to a room of 24 messages with a thread, opens "Earlier room" first and then the room, and types a
draft. At the smallest window Fabric allows and at 1200 x 800 it chooses Threads, Pins, Files and Messages, each with a
real click posted to the copy's own process on the tab, and after each reads:
- the header group and the four tabs through Accessibility: the same frames as before the first click, the clicked tab
  the selected one;
- the window's own picture (`in_app_picture`, the copy's drawing of itself, never the screen): the header's title row
  drawn as before the first click (at most 1 % of its pixels differ), and every tab's place in the tab row holding ink,
  not the card's plain colour (on develop 5f01d2e269 the three tabs' surfaces painted the card's colour over the header);
- on Messages again: the transcript shows the last message and the message box still holds the draft.
Then Threads by a real click, Back (the toolbar's, through Accessibility): the header names the same room and Messages is
selected; Forward: Threads again; Messages to finish. Back never shows "Earlier room" there.
What it does not read: frames between two reads (the one-frame rule is `theMarkAndTheContentChangeTogether` in
`ConversationTabsKeepTheHeaderCompositionTests`), and where the keyboard is (the same suite's
`messagesComesBackAsItWasLeft`).

    scripts/acceptance.sh --only K25 --instance <n>
"""

from __future__ import annotations

import os
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Row, row
from rows_k7 import Picture

ROOM = "Tab room"
EARLIER = "Earlier room"
TABS = ("Threads", "Pins", "Files", "Messages")
DRAFT = "half a thought about the tabs"
LAST = "tab message 24: the last one"
Frame = Tuple[float, float, float, float]


def frame_of(node: Dict[str, Any]) -> Frame:
    x, y, w, h = node["frame"]
    return float(x), float(y), float(w), float(h)


def header_parts(app: kit.App) -> Optional[Dict[str, Any]]:
    """The conversation header's group and its four tabs, by one read of the tree; None without a header."""
    tree = app.tree()
    header = next((n for n in tree if n["role"] == "AXGroup" and steps.HEADER in (n.get("title"), n.get("description"))
                   and n.get("frame")), None)
    if header is None:
        return None
    tabs = {}
    for name in TABS:
        tab = next((n for n in tree if n["role"] == "AXRadioButton" and kit.name_of(n) == name and n.get("frame")
                    and n["path"].startswith(header["path"] + "/")), None)
        tabs[name] = tab
    window = next(n for n in tree if n["role"] == "AXWindow" and n.get("frame"))
    return {"header": header, "tabs": tabs, "window": window}


def selected(parts: Optional[Dict[str, Any]]) -> Optional[str]:
    if parts is None:
        return None
    return next((name for name, tab in parts["tabs"].items() if tab is not None and str(tab.get("value")) == "1"), None)


def relative(frame: Frame, window: Frame) -> Frame:
    return frame[0] - window[0], frame[1] - window[1], frame[2], frame[3]


def picture(t: Row, app: kit.App, name: str, window: Frame) -> Picture:
    answer = app.in_app_picture(name, name)
    keep = os.environ.get("FABRIC_K25_PICTURES")
    if keep:
        folder = Path(keep)
        folder.mkdir(parents=True, exist_ok=True)
        kit.run(["/usr/bin/sips", "-s", "format", "png", str(answer["path"]), "--out", str(folder / f"{name}.png")], check=False)
    return Picture(Path(str(answer["path"])), window)


def title_row(shot: Picture, header: Frame, tabs: List[Frame]) -> List[Tuple[int, int, int, int]]:
    """The header's pixels above its tab row, one per point."""
    top_of_tabs = min(f[1] for f in tabs) - 4
    x0, y0, x1, y1 = shot.box((header[0], header[1], header[2], max(top_of_tabs - header[1], 1)))
    step = max(int(shot.scale), 1)
    return [shot.pixel(x, y) for y in range(y0, y1, step) for x in range(x0, x1, step)]


def ink(shot: Picture, frame: Frame) -> int:
    """How many pixels of `frame` differ from its most common colour: a drawn tab has its glyph's and label's."""
    pixels = shot.region(frame)
    if not pixels:
        return 0
    counts: Dict[Tuple[int, int, int], int] = {}
    for p in pixels:
        counts[p] = counts.get(p, 0) + 1
    return len(pixels) - max(counts.values())


@row("K25", "A conversation's tabs keep its header and tab row, Messages comes back as left, and Back walks the tabs", unlocked=True)
def k25(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    earlier = alice.create_room(EARLIER, invite=[bob.user_id])
    bob.join(earlier)
    alice.send_text(earlier, "a message in the earlier room")
    room = alice.create_room(ROOM, invite=[bob.user_id])
    bob.join(room)
    root = alice.send_text(room, "tab message 01: where should the review happen?")
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/k25-thread", {
        "msgtype": "m.text", "body": "in the small room",
        "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}}})
    for i in range(2, 24):
        alice.send_text(room, f"tab message {i:02d}: notes for the layout review")
    alice.send_text(room, LAST)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, EARLIER)
    app.select(f"role=AXCell;label={EARLIER}")
    steps.wait_open(t, app, EARLIER, 30)
    steps.wait_listed(t, app, ROOM)
    app.select(f"role=AXCell;label={ROOM}")
    steps.wait_open(t, app, ROOM, 30)
    steps.wait_transcript_shows(t, app, ROOM, LAST, 30)
    box = f"role=AXTextArea;label=Message {ROOM}"
    app.set(box, DRAFT)
    problems: List[str] = []
    for size in ((472, 480), (1200, 800)):
        t.note(app.resize(*size))
        time.sleep(1.2)
        problems += tabs_at(t, app, f"{size[0]}x{size[1]}", box)
    problems += back_and_forward(t, app)
    t.check(not problems, "every tab keeps the header and its tab row drawn where they were, Messages comes back with its "
            "transcript and draft, and Back and Forward walk the tabs of the same conversation"
            + ("" if not problems else ": " + "; ".join(problems)))


def tabs_at(t: Row, app: kit.App, size: str, box: str) -> List[str]:
    problems: List[str] = []
    before = header_parts(app)
    if before is None or any(tab is None for tab in before["tabs"].values()):
        return [f"{size}: no header with its four tabs before the first click"]
    window = frame_of(before["window"])
    header = relative(frame_of(before["header"]), window)
    tab_frames = {name: relative(frame_of(tab), window) for name, tab in before["tabs"].items()}
    first = picture(t, app, f"k25-{size}-before", window)
    baseline = title_row(first, header, list(tab_frames.values()))
    for name in TABS:
        query = f"path={before['tabs'][name]['path']}"
        app.click(query)
        try:
            t.wait(f"{name} selected after a real click on it ({size})", lambda: selected(header_parts(app)) == name, 10)
        except kit.Fail as failure:
            problems.append(f"{size} {name}: {failure}")
            continue
        time.sleep(0.6)
        now = header_parts(app)
        if now is None or any(tab is None for tab in now["tabs"].values()):
            problems.append(f"{size} {name}: the header or one of its tabs is gone")
            continue
        if relative(frame_of(now["header"]), window) != header:
            problems.append(f"{size} {name}: the header moved from {header} to {relative(frame_of(now['header']), window)}")
        for other, tab in now["tabs"].items():
            # A chosen tab's filled symbol may be half a point taller than its outline: its button grows about its middle.
            place = relative(frame_of(tab), window)
            if abs(place[0] - tab_frames[other][0]) > 0.5 or abs(place[1] - tab_frames[other][1]) > 1:
                problems.append(f"{size} {name}: the {other} tab moved from {tab_frames[other]} to {relative(frame_of(tab), window)}")
        shot = picture(t, app, f"k25-{size}-{name.lower()}", window)
        row_now = title_row(shot, header, list(tab_frames.values()))
        changed = sum(1 for a, b in zip(baseline, row_now) if a != b) + abs(len(baseline) - len(row_now))
        if changed > len(baseline) // 100:
            problems.append(f"{size} {name}: {changed} of {len(baseline)} points of the header's title row are drawn otherwise "
                            "than before the first click")
        blank = [other for other, frame in tab_frames.items() if ink(shot, frame) < 8]
        if blank:
            problems.append(f"{size} {name}: no tab drawn at the place of {blank} (the card's plain colour there)")
        t.note(f"{size} {name}: {changed} title row points changed, tabs drawn at {sorted(set(tab_frames) - set(blank))}")
    try:
        steps.wait_transcript_shows(t, app, ROOM, LAST, 10)
    except kit.Fail as failure:
        problems.append(f"{size}: Messages did not come back: {failure}")
    draft = (app.find(role="AXTextArea", label=f"Message {ROOM}") or {}).get("value")
    if draft != DRAFT:
        problems.append(f"{size}: the message box holds {draft!r} after Messages, not the draft {DRAFT!r}")
    return problems


def back_and_forward(t: Row, app: kit.App) -> List[str]:
    problems: List[str] = []
    parts = header_parts(app)
    if parts is None or parts["tabs"].get("Threads") is None:
        return ["no Threads tab before Back and Forward"]
    app.click(f"path={parts['tabs']['Threads']['path']}")
    t.wait("Threads selected", lambda: selected(header_parts(app)) == "Threads", 10)
    for step, wanted in (("back", "Messages"), ("forward", "Threads")):
        app.press(f"role=AXButton;id=fabric.toolbar.{step}")
        try:
            t.wait(f"{step.capitalize()}: {ROOM} with {wanted} selected",
                   lambda: selected(header_parts(app)) == wanted and steps.conversation(app).is_of(ROOM), 10)
            t.note(f"{step.capitalize()} after Threads: {ROOM}, {wanted}")
        except kit.Fail:
            shown = steps.conversation(app)
            problems.append(f"{step.capitalize()} showed {shown.name!r} with {selected(header_parts(app))!r} selected, not {ROOM} with {wanted}")
    parts = header_parts(app)
    if parts is not None and parts["tabs"].get("Messages") is not None:
        app.click(f"path={parts['tabs']['Messages']['path']}")
    return problems
