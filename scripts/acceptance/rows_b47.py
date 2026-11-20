"""B47: reactions stay with their message while the thread panel or the window is resized (the owner's report R12,
2026-11-17: reactions jumped to wrong places during a resize and settled only when it ended; fixed on
`reactions-stay-put-while-resizing`).

bob writes long messages, each with a few reactions, and a message with a thread reply; alice's Fabric opens the thread
card beside the conversation. While the app's per-frame read of its rows records (B30's `rows-record`, whose rows give
each message's text and reactions as parts with frames in the window), the row drags the divider beside the thread card
(row C6's drag, posted to the copy's own process; the pointer does not move), then resizes the window in steps.
Checked in every recorded frame, for every drawn message that has reactions: its reactions lie inside its own row, under
its own text, and start at the text's leading edge. The fixture's reacted plain messages also keep the same gap
between text and reactions, so a resize cannot move the pills away while the old text layout is still drawn.
Nothing comes to the front.
"""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List, Optional, Set, Tuple

import kit
import matrix
import rows_b30 as b30
import rows_b6 as b6
import rows_owner_1116 as o16
import steps
from kit import Fail, Row, row

SLACK = 0.5
# The reactions sit 5 pt below the text, whose recorded bounds extend 4 pt below the last line (runBottom).
PLAIN_TEXT_GAP = 1.0
LONG = "a long message whose lines rewrap as the conversation narrows and widens, with reactions under it; "
SIZES = ((1280, 820), (1180, 820), (1080, 820), (1180, 820), (1280, 820))


def misplaced(tick: Dict[str, Any], room: str, plain_events: Set[str]) -> List[str]:
    """The reacted messages with a placement fault in one frame, including the fixture rows whose text lagged."""
    found = []
    for state in tick.get("rows", []):
        parts = {p.get("name"): p.get("frame") for p in state.get("parts", [])}
        reactions, text, frame = parts.get("reactions"), parts.get("text"), state.get("frame")
        if not reactions or not text or not frame:
            continue
        inside = (frame[0] - SLACK <= reactions[0] and reactions[0] + reactions[2] <= frame[0] + frame[2] + SLACK
                  and frame[1] - SLACK <= reactions[1] and reactions[1] + reactions[3] <= frame[1] + frame[3] + SLACK)
        under = reactions[1] + reactions[3] <= text[1] + SLACK
        aligned = abs(reactions[0] - text[0]) <= 1.0
        if not (inside and under and aligned):
            found.append(f"“{str(state.get('label'))[:40]}” reactions {reactions} text {text} row {frame}")
            continue
        if (state.get("room") == room and not state.get("thread") and state.get("shown", True)
                and state.get("event") in plain_events):
            gap = text[1] - reactions[1] - reactions[3]
            if abs(gap - PLAIN_TEXT_GAP) > SLACK:
                found.append(f"“{str(state.get('label'))[:40]}” reactions separated from their text by {gap:.1f} pt "
                             f"(expected {PLAIN_TEXT_GAP:.1f} pt)")
    return found


def judge(ticks: List[Dict[str, Any]], what: str, room: str, plain_events: Set[str]) -> Tuple[List[str], str]:
    """Every frame of `ticks`."""
    bad = [(tick.get("tick"), misplaced(tick, room, plain_events)) for tick in ticks]
    bad = [(n, found) for n, found in bad if found]
    reacted = sum(1 for tick in ticks for s in b30.transcript_rows(tick.get("rows", []), room)
                  if s.get("shown", True) and any(p.get("name") == "reactions" for p in s.get("parts", [])))
    problems = [f"{what}: in {len(bad)} of {len(ticks)} frames a message's reactions left its place, first at frame "
                f"{bad[0][0]}: {bad[0][1][:2]}"] if bad else []
    if not reacted:
        problems.append(f"{what}: no frame drew a message with reactions")
    return problems, f"{what}: {len(ticks)} frame(s), {reacted} reacted row(s) read"


def frames_for(t: Row, seconds: float) -> None:
    started = time.monotonic()
    t.wait(f"{seconds:.1f} s of frames", lambda: time.monotonic() - started >= seconds, seconds + 5, interval=0.1)


@row("B47", "Reactions stay with their message while the thread panel or the window is resized (the owner's R12)",
     unlocked=True)
def b47(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)
    name = f"Reactions while resizing {tag}"
    room = steps.open_room(t, app, alice, bob, name)
    plain_events = set()
    for i in range(8):
        event = bob.send_text(room, f"{LONG * 2}{i} {tag}")
        plain_events.add(event)
        for key in ("👍", "🎉", "👀", "🚀", "✅"):
            bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.reaction/{secrets.token_hex(8)}",
                     {"m.relates_to": {"rel_type": "m.annotation", "event_id": event, "key": key}})
    words = f"the thread beside them {tag}"
    root = bob.send_text(room, words)
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}", {
        "msgtype": "m.text", "body": f"the reply {tag}",
        "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}}})
    steps.wait_transcript_shows(t, app, name, words, 30)
    t.note(f"window resized to 1280 x 820: {app.resize(1280, 820)}")
    b6.reply_in_thread(t, app, words)
    card = o16.frame(t.wait("the thread card", lambda: b6.thread_card(app), 15))
    problems: List[str] = []

    b30.record(app, "start")
    try:
        found = o16.splitter_left_of(app, card)
        if found is None:
            raise Fail(f"no divider beside the thread card; the window's splitters: {o16.splitters(app)}")
        divider, group = found
        box, outer = o16.line_frame(divider), o16.frame(group)
        y = box[1] - outer[1] + min(200, box[3] / 2)
        start = (box[0] - outer[0] + box[2] / 2, y)
        app.drag(f"path={group['path']}", start, (max(1, start[0] - 160), y))
        frames_for(t, 1.0)
    finally:
        dragged = b30.record(app, "stop")
    found_problems, account = judge(dragged, "dragging the thread panel's divider", room, plain_events)
    t.note(account)
    problems += found_problems

    b30.record(app, "start")
    try:
        for width, height in SIZES:
            app.resize(width, height)
            frames_for(t, 0.3)
    finally:
        resized = b30.record(app, "stop")
    found_problems, account = judge(resized, "resizing the window", room, plain_events)
    t.note(account)
    problems += found_problems
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note("in every frame of both resizes each message's reactions stayed inside its row, under its own text")
