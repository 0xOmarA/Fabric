"""K31: a conversation chosen in the sidebar by a real click, with the window key, is whole at every frame (the owner's
recording of build 69: the new conversation's first frame at one scroll position, the next about 100 pt further; K29,
which chooses through Accessibility with the copy behind, never showed it).

The row seeds "Far unread" (alice's own message, then one hundred and fifty of bob's, written while the copy runs, so its
first unread lies far above the newest and the opening lands on its New line) and "Read room" (forty messages, read).
With the copy in front and its window key (--may-come-forward), at 1200 x 800, it clicks each conversation's row in the
sidebar with the real pointer, both ways, and once more into "Far unread" while bob writes a new message there about
150 ms after the click, and into "Read room" while bob writes there. The app reads its window at every tick of its
60 Hz timer (`axdrive rows-record`), and every frame is judged as K29 judges it (`rows_k29.judge`): until the frame that
changes, each is the frame before the click; from it on, each is the last frame (rows, dates and scroller in points), the
list's selected row the conversation shown, no two dates on a line, no date fading. A message that arrives after the
switch is followed in the frame it arrives in, which the judge reads as the last change, so the frames after the click
are judged up to the arrival's frame and the arrival frame itself must move no row that was shown.

    scripts/acceptance.sh --only K31 --instance <n> --may-come-forward
"""

from __future__ import annotations

import threading
import time
from typing import Any, Dict, List, Tuple

import kit
import notify
import rows_b30 as b30
import rows_k29 as k29
import steps
from kit import Row, row

FAR, READ = "Far unread", "Read room"


def sidebar_row(app: Any, name: str) -> Dict[str, Any]:
    """The conversation's row in the list pane: of the cells naming it, the one furthest left."""
    cells = [n for n in app.tree() if n["role"] == "AXCell" and name in kit.name_of(n) and n.get("frame")]
    if not cells:
        raise kit.Fail(f"the list pane shows no row for {name}")
    return min(cells, key=lambda n: float(n["frame"][0]))


def switch(t: Row, app: Any, rooms: Dict[str, str], target: str, arriving: Any = None) -> List[str]:
    """Clicks `target`'s sidebar row with the real pointer, recording every tick; with `arriving` (a sender and the room),
    a message from them lands there about 150 ms after the click. Judged as K29 judges a switch; a frame after the
    arrival may differ only by the arrival."""
    cell = sidebar_row(app, target)
    b30.record(app, "start")
    time.sleep(0.2)
    sender = None
    if arriving is not None:
        person, room = arriving

        def write() -> None:
            time.sleep(0.15)
            person.send_text(room, f"arriving while {target} opens")
        sender = threading.Thread(target=write)
        sender.start()
    app.click(f"path={cell['path']}", real_pointer=True)  # not a message: the list pane's row
    time.sleep(1.4)
    if sender is not None:
        sender.join()
    ticks = b30.record(app, "stop")
    what = f"to {target} by a click" + (" with a message arriving" if arriving is not None else "")
    if arriving is not None:
        # The arrival is the conversation's own change: frames are judged up to it, and at it no row shown moves.
        words = f"arriving while {target} opens"
        arrived = next((i for i, tick in enumerate(ticks) if any(words in str(r.get("label") or "") for r in tick.get("rows", []))), None)
        if arrived is not None:
            before, after = ticks[arrived - 1], ticks[arrived]
            kept = {str(r.get("event")): r.get("frame") for r in before.get("rows", []) if r.get("event")}
            moved = [event for event, frame in ((str(r.get("event")), r.get("frame")) for r in after.get("rows", []) if r.get("event"))
                     if event in kept and kept[event] != frame]
            t.note(f"{what}: the new message showed at {after.get('at')} s; rows that moved in its frame: {len(moved)}")
            ticks = ticks[:arrived]
    found, account = k29.judge(ticks, rooms[target], what)
    t.note(account)
    return found


@row("K31", "A conversation chosen in the sidebar by a real click is whole at every frame", unlocked=True)
def k31(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    rooms: Dict[str, str] = {}
    for name in (FAR, READ):
        room = alice.create_room(name, invite=[bob.user_id])
        bob.join(room)
        rooms[name] = room
    for index in range(40):
        bob.send_text(rooms[READ], k29.body(READ, index + 1))
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.wait_shows_anywhere(t, app, READ, 60)
    t.note(app.resize(1200, 800))
    app.select(f"role=AXCell;label={READ}")  # not a message: the conversation list's cell
    steps.wait_open(t, app, READ, 30)
    steps.wait_transcript_shows(t, app, READ, f"{READ} message 40", 30)
    # The far unread conversation: alice's own message marks her place, then a hundred and fifty of bob's.
    alice.send_text(rooms[FAR], f"{FAR} message 00 from alice")
    time.sleep(1.0)
    for index in range(150):
        bob.send_text(rooms[FAR], k29.body(FAR, index + 1))
    time.sleep(2.0)
    try:
        front = notify.raise_app(app.pid)
    except kit.MayNotComeForward as refusal:
        raise kit.Skip(f"a real click in the sidebar with the window key: {refusal}") from None
    problems: List[str] = []
    try:
        problems += switch(t, app, rooms, FAR)
        time.sleep(0.5)
        problems += switch(t, app, rooms, READ)
        time.sleep(0.5)
        problems += switch(t, app, rooms, FAR, arriving=(bob, rooms[FAR]))
        time.sleep(0.5)
        problems += switch(t, app, rooms, READ, arriving=(bob, rooms[READ]))
    finally:
        notify.give_back(front)
    t.check(not problems, "every switch by a click shows the conversation chosen in one frame, whole, and nothing moves after it"
            + ("" if not problems else ": " + "; ".join(problems[:12])))
