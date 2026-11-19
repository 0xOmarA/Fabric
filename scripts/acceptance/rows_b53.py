"""B53. The thread card never opens empty: from the frame it shows, it draws its thread; a thread opened while the card
shows another keeps the one shown whole until the new one draws (thread-card-draws-as-it-opens, thread-card-switch-whole;
the owner's report, 2026-11-18).

bob starts two threads in alice's room, each with two replies. alice opens the first thread (the message's Reply in
Thread action, through Accessibility; the copy never comes forward), then the second while the card shows the first.
The app's rows and its tables' placements are read in-app at every tick of a 60 Hz timer (`axdrive rows-record`, the
rate of a test copy's timer frames) from before each opening until 2 s after it; the judgement reads, at every tick:

1. once the card's table is drawn, a row of the card draws text (its root or a reply): never the card's header over an
   empty list;
2. while the second thread opens, every tick's card draws the first thread or the second, never neither.

What it cannot see: anything between two ticks, and the card's header itself (the read lists tables and rows, not the
header's words).

On develop 4ddd5c3ea2 with the recorder (2026-11-18 23:06): the first card's table was drawn at tick 28 and its thread
at tick 31, so three ticks drew the card over an empty list; while the second thread opened, the card drew neither
thread from tick 29 until the second drew at tick 32. The row fails there, as the owner reported.
"""

from __future__ import annotations

import json
import secrets
import time
from collections import Counter
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import rows_b6 as b6
import steps
from kit import Fail, Row, row
from rows_b30 import record


def card_rows(rows: List[Dict[str, Any]], edge: float) -> List[Dict[str, Any]]:
    """The rows a tick draws in the card's column (at or right of `edge`)."""
    return [r for r in rows if r["frame"][0] >= edge - 1 and r.get("shown", True)]


def judge_opening(ticks: List[Dict[str, Any]], tables_before: List[str], edge: float, texts: List[str],
                  others: List[str]) -> Tuple[List[str], str]:
    """The ticks of an opening. A first opening (no `others`): once a table appears that was not drawn before (the
    card's, by the tick's tables), each tick's card must draw a row holding one of `texts`. A switch (`others`, the
    thread the card shows): from the first tick, each tick's card must draw a row of `texts` or of `others`. Returns the
    problems and a summary."""
    problems: List[str] = []
    seen_card = None
    drew = None
    for tick in ticks:
        if "tables" not in tick:
            raise Fail(f"tick {tick.get('tick')} carries no tables: the copy's driver does not read them per tick")
        new = list((Counter(t.get("tableLabel", "") for t in tick["tables"]) - Counter(tables_before)).elements())
        mine = card_rows([r for r in tick["rows"] if "label" in r], edge)
        holds = [r for r in mine if r.get("text") and any(w in (r.get("label") or "") for w in texts + others)]
        if seen_card is None and (others or new):
            seen_card = tick
        if seen_card is not None and not holds and len(problems) < 6:
            what = "the card draws no row of either thread" if others else "the card's table is drawn and the card draws no row of the thread"
            problems.append(f"tick {tick['tick']} ({tick['at']:.3f} s): {what}"
                            f" ({len(mine)} rows in its column: {[r.get('label', '')[:40] for r in mine][:3]})")
        if drew is None and any(any(w in (r.get("label") or "") for w in texts) for r in holds):
            drew = tick
    summary = (f"{len(ticks)} ticks; "
               + ("the card shown from the first tick" if others else
                  "the card's table first drawn at " + (f"tick {seen_card['tick']} ({seen_card['at']:.3f} s)" if seen_card else "no tick"))
               + "; the opened thread first drawn at "
               + (f"tick {drew['tick']} ({drew['at']:.3f} s)" if drew else "no tick"))
    if seen_card is None:
        problems.append("no tick draws a table the window did not draw before the opening: the card's table was not found")
    if drew is None:
        problems.append("the opened thread was never drawn in the card during the read")
    return problems, summary


@row("B53", "The thread card never opens empty, and a thread opened in it keeps the shown one whole until it draws",
     unlocked=True)
def b53(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    name = f"Threads room {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    app.wait_for(f"the conversation list to hold “{name}”", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    roots, replies = [f"the first plan {tag}", f"the second plan {tag}"], {}
    for root_text in roots:
        root = bob.send_text(room, root_text)
        replies[root_text] = [f"reply {n} to {root_text}" for n in (1, 2)]
        for text in replies[root_text]:
            bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
                     {"msgtype": "m.text", "body": text, "m.relates_to": {
                         "rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}}})
    t.wait("both threads' roots in the conversation", lambda: all(b6.message_row(app, r) for r in roots), 30)
    problems: List[str] = []
    window_width = None
    tables_before: List[str] = []
    for index, root_text in enumerate(roots):
        texts = [root_text] + replies[root_text]
        others = ([roots[0]] + replies[roots[0]]) if index == 1 else []
        record(app, "start")
        time.sleep(0.3)
        way = b6.reply_in_thread(t, app, root_text)
        time.sleep(2.0)
        ticks = record(app, "stop")
        (t.folder / f"ticks-{index + 1}.jsonl").write_text("\n".join(json.dumps(tick) for tick in ticks))
        if index == 0:
            tables_before = [x.get("tableLabel", "") for x in (ticks[0].get("tables", []) if ticks else [])]
        card = t.wait("the thread card", lambda: b6.thread_card(app), 10)
        window = next((n for n in app.tree() if n["role"] == "AXWindow" and n.get("frame")), None)
        # The rows' frames are in the window; across, a window's and the screen's coordinates differ by its left edge.
        edge = (card.get("frame") or [0])[0] - ((window or {}).get("frame") or [0])[0]
        found, summary = judge_opening(ticks, tables_before, edge, texts, others)
        t.note(f"opening “{root_text}” through {way}: {summary}; ticks kept in {t.folder / f'ticks-{index + 1}.jsonl'}")
        problems += [f"opening “{root_text}”: {p}" for p in found]
    if problems:
        raise Fail(" | ".join(problems))
