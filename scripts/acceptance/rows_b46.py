"""B46: a conversation with unread messages opens at the first of them, under the New line (the owner's report R10,
2026-11-17: "no way to see where the unread messages start"; fixed on `opens-at-the-first-unread`).

alice writes in the conversation (so she has read it up to her own message), goes to another conversation, and bob
writes UNREAD more messages, over several screens. alice then chooses the conversation in the sidebar while the app's
per-frame read of its rows records (B30's `rows-record`). Checked:
(a) in every frame from the first that draws this conversation, bob's first unread message is drawn and his newest is
    not (the conversation opens at the first unread, never at its end and then jumping back);
(b) once it settles, the transcript shows the New line above the first unread message (read through Accessibility).
Nothing is clicked; nothing comes to the front.
"""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import rows_b30 as b30
import rows_b6 as b6
import steps
from kit import Fail, Row, row

UNREAD = 60


def judge(ticks: List[Dict[str, Any]], mark: str, first: str, newest: str) -> Tuple[List[str], str]:
    """(a) over the recorded frames: from the first frame that draws a row holding `mark`, every frame draws `first`
    and none draws `newest`."""
    def holds(tick: Dict[str, Any], words: str) -> bool:
        return any(words in str(r.get("label") or "") for r in tick.get("rows", []))

    def draws(tick: Dict[str, Any], words: str) -> bool:
        """A row holding `words` that its list shows: a row view the table keeps loaded outside the visible part of the
        list (prepared beyond its edge) is not drawn on screen."""
        return any(words in str(r.get("label") or "") and r.get("shown", True) for r in tick.get("rows", []))

    start = next((i for i, tick in enumerate(ticks) if holds(tick, mark)), None)
    if start is None:
        return ["no recorded frame drew the conversation"], f"{len(ticks)} frame(s), none of the conversation"
    shown = ticks[start:]
    without_first = [tick.get("tick") for tick in shown if not draws(tick, first)]
    at_end = [tick.get("tick") for tick in shown if draws(tick, newest)]
    loaded = [tick for tick in shown if holds(tick, newest) and not draws(tick, newest)]
    problems: List[str] = []
    if without_first:
        problems.append(f"{len(without_first)} of {len(shown)} frames after the conversation showed did not draw the first "
                        f"unread message {without_first[:6]}")
    if at_end:
        problems.append(f"{len(at_end)} of {len(shown)} frames drew the newest message: the conversation opened at its end "
                        f"{at_end[:6]}")
    where = ""
    if loaded:
        rows = [r for r in loaded[0].get("rows", []) if newest in str(r.get("label") or "")]
        where = (f"; {len(loaded)} frame(s) held the newest message's row view loaded but not shown (first: tick "
                 f"{loaded[0].get('tick')}, frame {rows[0].get('frame') if rows else '?'})")
    return problems, f"{len(shown)} frame(s) of the conversation{where}"


def new_line_above(tree: List[Dict[str, Any]], first: str) -> Tuple[bool, str]:
    """(b): a "New" line in the transcript above the first unread message (Accessibility frames, y down). Both are
    looked for in the open conversation's transcript (the table named "Messages") only: the conversation list's preview
    may quote a message, and a "New" elsewhere is not the line."""
    table = next((n for n in tree if n["role"] == "AXTable" and kit.name_of(n) == "Messages"), None)
    inside = [n for n in tree if table is not None and n["path"].startswith(table["path"] + "/")]
    message = next((n for n in inside if n["role"] in ("AXCell", "AXRow", "AXGroup") and first in kit.name_of(n)), None)
    # The line's row reads "New messages" to assistive tools (`timelineReadMarker`); "New" is the word it draws.
    line = next((n for n in inside if (n["role"] in ("AXStaticText", "AXCell", "AXRow") and kit.name_of(n).strip() in ("New", "New messages"))
                 or str(n.get("value") or "").strip() in ("New", "New messages")), None)
    if message is None or line is None:
        return False, f"first unread message {'found' if message else 'not found'}, New line {'found' if line else 'not found'}"
    above = (line.get("frame") or [0, 1e9])[1] <= (message.get("frame") or [0, 0])[1]
    return above, f"New line at y {(line.get('frame') or [0, 0])[1]}, first unread at y {(message.get('frame') or [0, 0])[1]}"


@row("B46", "A conversation with unread messages opens at the first of them, under the New line (the owner's R10)",
     unlocked=True)
def b46(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)
    other, name = f"Other room {tag}", f"Unread room {tag}"
    steps.open_room(t, app, alice, bob, other)
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    alice.send_text(room, f"alice read up to here {tag}")
    first = f"unread message 0 {tag}"
    newest = f"unread message {UNREAD - 1} {tag}"
    for i in range(UNREAD):
        bob.send_text(room, f"unread message {i} {tag}")
    steps.wait_shows_anywhere(t, app, name, 60)

    b30.record(app, "start")
    try:
        app.select(f"role=AXCell;label={name}")
        steps.wait_open(t, app, name, 30)
        t.wait("the first unread message on screen", lambda: b6.message_row(app, first), 20)
        started = time.monotonic()
        t.wait("2 s of frames", lambda: time.monotonic() - started >= 2.0, 7, interval=0.2)
    finally:
        ticks = b30.record(app, "stop")
    problems, account = judge(ticks, tag, first, newest)
    t.note(account)
    above, where = new_line_above(app.tree(), first)
    t.note(where)
    if not above:
        problems.append(f"the New line does not stand above the first unread message ({where})")
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note("the conversation opened at its first unread message under the New line, and never drew its newest")
