"""K24: the thread panel opens and closes in one frame (the owner's report of 2026-11-24: on "2 replies" the transcript
took its narrow width at once while the panel slid in over about 300 ms with the window's background between them, the
transcript drew its old and new rows over each other, the opened message moved and came back, and the panel's rows
arrived while it slid; Slack's Mac app animates none of it).

bob writes long messages and a long root with two thread replies, then a few short messages. alice's Fabric shows the
conversation in a 1400 x 900 window and opens the root's thread (its Reply in Thread action, the path a click on
"2 replies" takes), then closes it with Close Thread, while the app's per-frame read records (B30's `rows-record`: each
list's frame and its frame as Core Animation draws it that tick, the rows with their frames, the layers that animate).
Checked for the opening and for the closing, in every recorded frame from the first that differs from the frame before
the request: the conversation's list is at its final x and width as drawn, the panel's list is at its final x and width
as drawn (or absent once closed), the space between them is the final one (no window background in between), the opened
message stands where the last frame has it, no layer of the window animates (the window's running indicators, a
caret's blink or a spinner running at rest too, excepted), and the panel's first frame already draws the root and both replies. The opened
message stands in the last frame where it stood before the opening.

Then the owner's tall case (2026-11-24, Motion rule 5): a root of about seven lines at 1200 x 800 at the foot of the
transcript, which re-wraps to ten lines when the panel opens, opened by a REAL click on its replies line and closed by a
real click on the panel's close button, with the copy in front (only a run with --may-come-forward; otherwise that part
is reported as not run). In every recorded frame of the opening the replies line (the root row's foot) stands where it
stood before the click; after the closing every message row stands where it stood before the opening; the replies line
says how many replies there are, without "new", while the panel shows them.

    scripts/acceptance.sh --only K24 --instance <n>
"""

from __future__ import annotations

import json
import secrets
import time
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import notify
import rows_b30 as b30
import rows_b6 as b6
import steps
from kit import Fail, Row, row

SLACK = 0.5
LONG = ("Sharing a few field notes from our launch research before the review: the strongest signal is keeping the first "
        "week simple and visible for everyone who joins, and the second is a short written summary. ")


def lists(tick: Dict[str, Any]) -> List[List[float]]:
    """The timeline lists of the tick (the conversation's, and the thread panel's when it shows), left to right, each at
    its frame in the window. A slide or a fade between two places shows in `animating`; a tick read inside the turn
    that moved the lists, before Core Animation commits it, draws the frame before it (its `shownFrame`), so the frames
    are judged as laid out and the motion by the layers that animate."""
    found = [t for t in tick.get("tables", []) if t.get("table") == "TimelineTableView" and t.get("frame")]
    return sorted((t["frame"] for t in found), key=lambda f: f[0])


def root_y(tick: Dict[str, Any], room: str, root: str) -> Optional[float]:
    """The opened message's row's top in the window (window coordinates rise upward: y plus height)."""
    rows = [r for r in b30.transcript_rows(tick.get("rows", []), room) if r.get("event") == root]
    return rows[0]["frame"][1] + rows[0]["frame"][3] if rows else None


def thread_rows(tick: Dict[str, Any], room: str, root: str) -> int:
    """How many rows the panel's list draws."""
    return len([r for r in tick.get("rows", []) if r.get("room") == room and r.get("thread") == root and r.get("shown", True)])


def moving(tick: Dict[str, Any], resting: List[str]) -> List[str]:
    """The layers that animate in the tick and not at rest: the caret's blink and a spinner run in every frame, the
    rest frame included; a slide or a fade runs only while it lasts."""
    left = list(resting)
    found = []
    for entry in tick.get("animating", []):
        if entry in left:
            left.remove(entry)
        else:
            found.append(entry)
    return found


def judge(ticks: List[Dict[str, Any]], what: str, room: str, root: str, opening: bool) -> Tuple[List[str], str]:
    """Every frame from the first that differs from the frame before the request equals the last frame."""
    if len(ticks) < 3:
        return [f"{what}: only {len(ticks)} frame(s) recorded"], f"{what}: {len(ticks)} frame(s)"
    before, last = ticks[0], ticks[-1]

    def shape(tick: Dict[str, Any]) -> Tuple[Any, ...]:
        return tuple(tuple(round(v) for v in (f[0], f[2])) for f in lists(tick))

    first = next((i for i, tick in enumerate(ticks) if shape(tick) != shape(before)), None)
    if first is None:
        return [f"{what}: no recorded frame changed"], f"{what}: {len(ticks)} frame(s), none changed"
    problems: List[str] = []
    final_lists, final_y = lists(last), root_y(last, room, root)
    for tick in ticks[first:]:
        at = f"{what}, frame {tick['tick']} ({tick['at']:.3f} s)"
        drawn = lists(tick)
        if len(drawn) != len(final_lists):
            problems.append(f"{at}: {len(drawn)} list(s) drawn, {len(final_lists)} at rest")
        else:
            for got, want in zip(drawn, final_lists):
                if abs(got[0] - want[0]) > SLACK or abs(got[2] - want[2]) > SLACK:
                    problems.append(f"{at}: a list drawn at x {got[0]} width {got[2]}, at rest x {want[0]} width {want[2]}")
        y = root_y(tick, room, root)
        if y is not None and final_y is not None and abs(y - final_y) > SLACK:
            problems.append(f"{at}: the opened message at y {y}, at rest {final_y}")
        animating = moving(tick, last.get("animating", []))
        if animating:
            problems.append(f"{at}: animating {animating[:4]}")
    if opening and thread_rows(ticks[first], room, root) < 3:
        problems.append(f"{what}: the panel's first frame draws {thread_rows(ticks[first], room, root)} row(s), not the root and its "
                        "two replies")
    before_y = root_y(before, room, root)
    if before_y is not None and final_y is not None and abs(before_y - final_y) > SLACK:
        problems.append(f"{what}: the opened message stood at y {before_y} before and {final_y} after")
    account = (f"{what}: {len(ticks)} frames, first changed {ticks[first]['tick']} ({ticks[first]['at']:.3f} s); lists at rest "
               f"{final_lists}; message y before {before_y}, at rest {final_y}; {len(problems)} problem(s)")
    return problems[:12], account


def frames_for(t: Row, seconds: float) -> None:
    started = time.monotonic()
    t.wait(f"{seconds:.1f} s of frames", lambda: time.monotonic() - started >= seconds, seconds + 5, interval=0.1)


@row("K24", "The thread panel opens and closes in one frame, the opened message keeping its place", unlocked=True)
def k24(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)
    name = f"Panel in one frame {tag}"
    room = steps.open_room(t, app, alice, bob, name)
    for i in range(10):
        bob.send_text(room, f"{LONG}{i} {tag}")
    words = f"the thread to open {tag}"
    root = bob.send_text(room, f"{words}: {LONG}")
    for i in range(2):
        bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}", {
            "msgtype": "m.text", "body": f"reply {i} {tag}",
            "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}}})
    for i in range(3):
        bob.send_text(room, f"after {i} {tag}")
    steps.wait_transcript_shows(t, app, name, words, 30)
    t.note(f"window resized to 1400 x 900: {app.resize(1400, 900)}")
    frames_for(t, 1.0)
    problems: List[str] = []

    b30.record(app, "start")
    try:
        frames_for(t, 0.2)
        way = b6.reply_in_thread(t, app, words)
        t.wait("the thread card", lambda: b6.thread_card(app), 15)
        frames_for(t, 1.0)
    finally:
        opened = b30.record(app, "stop")
    t.note(f"opened by {way}")
    (t.folder / "k24-opening.json").write_text(json.dumps(opened))
    found, account = judge(opened, "opening", room, root, opening=True)
    t.note(account)
    problems += found

    b30.record(app, "start")
    try:
        frames_for(t, 0.2)
        app.press("role=AXButton;exact=Close Thread")
        t.wait("the thread card closed", lambda: b6.thread_card(app) is None, 15)
        frames_for(t, 1.0)
    finally:
        closed = b30.record(app, "stop")
    (t.folder / "k24-closing.json").write_text(json.dumps(closed))
    found, account = judge(closed, "closing", room, root, opening=False)
    t.note(account)
    problems += found
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note("the panel opened and closed in one frame each, the opened message in its place throughout")
    tall_case(t, app, alice, bob, tag)


TALL = " ".join(f"Line {i}: the header keeps its star, the bell and the people stack, and the tabs sit under the name."
                for i in range(1, 8))


def message_frames(tick: Dict[str, Any], room: str) -> Dict[str, List[float]]:
    """Every message row of the conversation the tick drew, by event."""
    return {r["event"]: r["frame"] for r in b30.transcript_rows(tick.get("rows", []), room) if r.get("event") and r.get("shown", True)}


def open_listed(t: Row, app: kit.App, name: str) -> None:
    """Opens the conversation `name` from the list once its row stands still. A select made while the list replaces the
    new conversation's row (its invitation row giving way to the joined one) is refused, the earlier conversation keeping
    the selection (run 3 of twelve on build 77: "the row is place 1 of 3; the table holds places 2"), so the select is
    made again, by the stated wait, until the window shows the conversation."""
    steps.wait_listed(t, app, name)

    def opened() -> bool:
        try:
            app.select(f"role=AXCell;label={name}")
            steps.wait_open(t, app, name, 2)
        except Fail:
            return False
        return True

    t.wait(f"the conversation “{name}” opened from the list", opened, 30, interval=0.5)


def tall_case(t: Row, app: kit.App, alice: matrix.User, bob: matrix.User, tag: str) -> None:
    """The owner's tall root at the foot of the view, opened by a real click on its replies line and closed by a real
    click on the close button; see the module's description."""
    name = f"Tall root {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    open_listed(t, app, name)
    for i in range(6):
        bob.send_text(room, f"{LONG}{i} {tag}")
    root = bob.send_text(room, f"{TALL} {tag}")
    for i in range(2):
        bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}", {
            "msgtype": "m.text", "body": f"tall reply {i} {tag}",
            "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}}})
    steps.wait_transcript_shows(t, app, name, f"Line 7: the header", 30)
    t.note(f"window resized to 1200 x 800: {app.resize(1200, 800)}")

    def bar() -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if n.get("role") == "AXButton" and "repl" in (n.get("label") or n.get("description") or "")
                     and "Thread" not in (n.get("label") or "")), None)

    found = t.wait("the tall root's replies line", bar, 20)
    frames_for(t, 0.5)
    try:
        front = notify.raise_app(app.pid)
    except kit.MayNotComeForward as refusal:
        t.note(f"[the tall case] {refusal}")
        raise kit.Skip(f"the tall case needs the copy in front for its real clicks: {refusal}; the parts that ran passed")
    problems: List[str] = []
    try:
        (t.folder / "pictures").mkdir(exist_ok=True)
        before_picture = app.in_app_picture("tall-before", "the window before the click")
        b30.record(app, "start")
        try:
            frames_for(t, 0.2)
            app.click(f"path={found['path']}")
            t.wait("the thread card", lambda: b6.thread_card(app), 15)
            open_picture = app.in_app_picture("tall-open", "the window with the panel open")
            frames_for(t, 1.0)
        finally:
            opened = b30.record(app, "stop")
        said = (bar() or {}).get("label") or (bar() or {}).get("description") or ""
        b30.record(app, "start")
        try:
            frames_for(t, 0.2)
            app.click("role=AXButton;exact=Close Thread")
            t.wait("the thread card closed", lambda: b6.thread_card(app) is None, 15)
            frames_for(t, 1.0)
        finally:
            closed = b30.record(app, "stop")
    finally:
        notify.give_back(front)
    (t.folder / "k24-tall-opening.json").write_text(json.dumps(opened))
    (t.folder / "k24-tall-closing.json").write_text(json.dumps(closed))
    t.note(f"pictures: {before_picture.get('path')} and {open_picture.get('path')}")
    before = message_frames(opened[0], room)
    if root not in before:
        raise Fail("the tall root was not drawn before the click")
    foot = before[root][1]
    largest = 0.0
    grew = 0.0
    for tick in opened:
        frame = message_frames(tick, room).get(root)
        if frame is None:
            continue
        grew = max(grew, frame[3] - before[root][3])
        moved = abs(frame[1] - foot)
        largest = max(largest, moved)
        if moved > SLACK:
            problems.append(f"opening, frame {tick['tick']} ({tick['at']:.3f} s): the replies line at y {frame[1]}, before the click {foot}")
    if grew < 20:
        problems.append(f"the tall root grew by {grew} pt only: it did not re-wrap taller")
    if "new" in said.lower() or "repl" not in said.lower():
        problems.append(f"the replies line says “{said}” while the panel shows the replies")
    largest_close = 0.0
    gone = [tick for tick in closed if len(lists(tick)) == 1]
    if not gone:
        problems.append("no recorded frame of the closing is without the panel")
    for tick in gone:
        for event, frame in message_frames(tick, room).items():
            if event not in before:
                continue
            difference = max(abs(a - b) for a, b in zip(frame, before[event]))
            largest_close = max(largest_close, difference)
            if difference > SLACK:
                problems.append(f"closing, frame {tick['tick']} ({tick['at']:.3f} s): a message at {frame}, before the opening {before[event]}")
    t.note(f"tall case: {len(opened)} frames read opening, {len(closed)} closing; the root grew {grew} pt; largest move of the "
           f"replies line {largest} pt; largest difference after closing {largest_close} pt; the line says “{said}”")
    if problems:
        raise Fail(f"{len(problems)} problem(s) in the tall case: " + " | ".join(problems[:12]))
    t.note("the tall case: the replies line stayed under the click in every frame, and closing gave every message its place")
