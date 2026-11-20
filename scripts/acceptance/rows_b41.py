"""B41: a conversation opened again does not flash to its folded line (fixed by `reopen-keeps-its-window`, on develop
since 21:08: a conversation opened again reads the window it shows, so it no longer flashes to its folded line and grows
back).

The room of row B29: 60 messages, then 450 joins and profile changes of ten people, which fold into one line, sent
paced while the app runs (B29's `send_paced`). alice opens it and the list settles; she opens another conversation
(which holds a message of its own) and comes back to it while the app's per-frame read of its rows records (`axdrive
rows-record`, B30's read, at every tick of the copy's timer frames). Checked over the frames of the return:
(a) from the first frame after the other conversation's rows left, every frame draws some of this conversation's
    messages: no frame shows the folded line alone;
(b) the return draws this conversation's messages at all within RETURN seconds.
Read only; the conversations are chosen in the sidebar through Accessibility; nothing comes to the front.
"""

from __future__ import annotations

import secrets
import time
from typing import Any, Callable, Dict, List, Tuple

import kit
import rows_b29 as b29
import rows_b30 as b30
import rows_b6 as b6
import rows_b7 as b7
import steps
from kit import Fail, Row, row

RETURN = 3.0
MARK = "before the stretch"


def judge(ticks: List[Dict[str, Any]], mine: str, theirs: str, room: str, other_room: str) -> Tuple[List[str], str]:
    """(a) and (b) over the recorded `ticks`: rows whose label holds `mine` are this conversation's, `theirs` the other's.
    Returns the problems and a one-line account."""
    def count(tick: Dict[str, Any], room: str, words: str) -> int:
        """Count matching events drawn in the intended conversation."""
        return sum(bool(r.get("event")) and r.get("shown", True) and words in str(r.get("label"))
                   for r in b30.transcript_rows(tick.get("rows", []), room))

    counts = [(tick.get("tick"), count(tick, room, mine), count(tick, other_room, theirs)) for tick in ticks]
    left = next((i for i, (_, _, other) in enumerate(counts) if other == 0), None)
    if left is None:
        return ["the other conversation's rows never left the window in the recording"], f"{len(ticks)} frame(s), all of the other"
    after = counts[left:]
    first = next((i for i, (_, own, _) in enumerate(after) if own > 0), None)
    if first is None:
        return [f"in {len(after)} frame(s) after the other conversation left, none drew this conversation's messages"], \
               f"{len(after)} frame(s) after the switch, none of this conversation"
    folded = [tick for tick, own, _ in after if own == 0]
    problems: List[str] = []
    if folded:
        problems.append(f"{len(folded)} of the {len(after)} frames after the switch drew none of this conversation's "
                        f"messages, ticks {folded[:8]}; " + "; ".join(
                            f"tick {tick.get('tick')} drew {drawn_in(tick)}" for tick in ticks[left:]
                            if tick.get("tick") in folded[:4]))
    shown = [own for _, own, _ in after]
    return problems, (f"{len(after)} frame(s) after the switch; its messages drawn per frame: min {min(shown)}, max "
                      f"{max(shown)}; first drawn at frame {first}")


def drawn_in(tick: Dict[str, Any]) -> str:
    """What one recorded frame drew: each row's kind and the start of its label, or that it drew no row at all."""
    rows = tick.get("rows", [])
    if not rows:
        return "no row at all"
    return str([f"{r.get('kind') or '?'}: {str(r.get('label') or '')[:50]}" for r in rows[:6]])


@row("B41", "A conversation opened again shows its rows at once and never flashes to its folded line", unlocked=True)
def b41(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    people = [server.register(f"person{index}") for index in range(b29.PEOPLE)]
    proxy = b7.Recorder(t, server.port)
    app = t.launch(agent=False)
    steps.sign_in(t, app, b7.Through(proxy.url), alice)
    tag = secrets.token_hex(2)
    other, folded = f"Other room {tag}", f"Folded room {tag}"
    other_room = steps.open_room(t, app, alice, bob, other)
    theirs = f"a word in the other room {tag}"
    bob.send_text(other_room, theirs)
    room = bob.create_room(folded, invite=[alice.user_id] + [p.user_id for p in people])
    alice.join(room)
    steps.wait_shows_anywhere(t, app, folded, 60)
    last_message = f"the last message {MARK} {tag}"
    bodies = [f"message {index} {MARK} {tag}" for index in range(b29.OLDER - 1)] + [last_message]
    b29.send_paced(t, proxy, [lambda body=body: bob.send_text(room, body) for body in bodies], "messages")
    sends: List[Callable[[], Any]] = [lambda p=p: p.join(room) for p in people]
    for change in range(b29.STRETCH - b29.PEOPLE):
        person = people[change % b29.PEOPLE]
        sends.append(lambda p=person, change=change: b29.set_state(
            p, room, "m.room.member", p.user_id, {"membership": "join", "displayname": f"Person {change % b29.PEOPLE} name {change}"}))
    b29.send_paced(t, proxy, sends, "joins and profile changes")

    b29.open_from(t, app, other, folded)
    t.wait("the folded conversation's last message drawn", lambda: b6.message_row(app, last_message), 60)
    settled = time.monotonic()
    t.wait("a second for the list to settle", lambda: time.monotonic() - settled >= 1.0, 5, interval=0.2)
    app.select(f"role=AXCell;label={other}")
    steps.wait_open(t, app, other, 30)
    t.wait("the other conversation's message drawn", lambda: b6.message_row(app, theirs), 30)
    b30.record(app, "start")
    try:
        app.select(f"role=AXCell;label={folded}")
        steps.wait_open(t, app, folded, 30)
        t.wait("the return to settle", lambda: b6.message_row(app, last_message), RETURN + 10)
        back = time.monotonic()
        t.wait(f"{RETURN:.0f} s of frames after the return", lambda: time.monotonic() - back >= RETURN, RETURN + 5, interval=0.2)
    finally:
        ticks = b30.record(app, "stop")
    problems, account = judge(ticks, f"{MARK} {tag}", theirs, room, other_room)
    t.note(f"recorded {len(ticks)} frame(s) of the return: {account}")
    if problems:
        raise Fail(" | ".join(problems))
    t.note("from the first frame after the switch, every frame drew this conversation's messages: no folded line alone")
