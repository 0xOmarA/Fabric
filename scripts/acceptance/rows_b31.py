"""B31: every row view stays on its row after an update above the rows on screen (the owner's report of 2026-11-16: a
blank band, and the newest message drawn below the end of the conversation until it was opened again).

In a conversation of OLDER messages, open at its newest, bob deletes one more than a screen above the end. The deleted
message becomes its one-line removal row, of another height, out of sight. Once the window has the deletion (an anchor
bob sends in another conversation afterwards shows in the conversation list, and the rows read the same for QUIET
seconds), the row reads in the app (`axdrive rows`, an in-app read of the row views and of each table's placement,
never of pixels: `SuiteRows`):
(a) no row view of the transcript's table is off its row's rectangle (`rect(ofRow:)`): the table's placement line says
    how many are off and by how much at most;
(b) the messages shown on screen before the deletion are shown at the same place after it.
On develop (since 806a57cd9, 2026-11-17 02:08, TimelineTableView `placeRowViews`) both hold. Before that commit AppKit
placed the row views inside `endUpdates` by an estimate of the removal row's height, and when its real height was asked
for later, the rows under it moved while their views did not: (a) fails there with every loaded row view under the
deleted one off its row by the difference in height, so this row run on build 10's commit is the proof that it can fail.
What the row cannot see: pixels (a view on its row can still draw wrong), and the frames between two reads.
"""

from __future__ import annotations

import secrets
import time
import uuid
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import rows_b30 as b30
import steps
from kit import Fail, Row, row

# Messages in the conversation: several screens.
OLDER = 60
# The message deleted, counted from the oldest: more than a screen above the end.
DELETED = 12
# How long the rows must read the same before the update counts as settled.
QUIET = 1.5
# The tolerance of a placement or a move, in points (frames are read to a tenth of a point).
SLACK = 0.5


def transcript_placement(lines: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """The transcript's table's placement line (TimelineTableView), or None."""
    return next((line for line in lines if line.get("table") == "TimelineTableView"), None)


def shown_frames(lines: List[Dict[str, Any]], words: List[str]) -> Dict[str, List[float]]:
    """The frames of the messages among `words` whose rows are shown now, by their words."""
    found: Dict[str, List[float]] = {}
    for line in lines:
        label = line.get("label") or ""
        if not line.get("shown"):
            continue
        for text in words:
            if text in label:
                found[text] = line["frame"]
    return found


def judge(before: List[Dict[str, Any]], after: List[Dict[str, Any]], words: List[str]) -> Tuple[List[str], str]:
    """The problems an update shows, and a summary for the evidence."""
    problems: List[str] = []
    placed = transcript_placement(after)
    if placed is None:
        problems.append("the transcript's table reported no placement")
    elif placed["off"] or placed["largest"] > SLACK:
        problems.append(f"{placed['off']} of {placed['loaded']} row views are off their rows, the largest by "
                        f"{placed['largest']:g} pt")
    first, then = shown_frames(before, words), shown_frames(after, words)
    if not first:
        problems.append("no message read as shown before the update")
    moved = [f"“{w}” from y {first[w][1]:g} to {then[w][1]:g}" if w in then else f"“{w}” no longer shown"
             for w in first if w not in then or abs(then[w][1] - first[w][1]) > SLACK]
    if moved:
        problems.append(f"{len(moved)} of {len(first)} messages on screen moved: {'; '.join(moved[:4])}")
    summary = (f"{len(first)} messages on screen before, {len(then)} after; "
               + (f"placement {placed['off']} of {placed['loaded']} off, largest {placed['largest']:g} pt" if placed else
                  "no placement"))
    return problems, summary


def read(app: kit.App) -> List[Dict[str, Any]]:
    return b30.record_now(app)


@row("B31", "A row view stays on its row after an update above the rows on screen (a deletion a screen above the end)",
     unlocked=True)
def b31(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)
    name = f"Placement {tag}"
    room = steps.open_room(t, app, alice, bob, name)
    words = [f"older {number:02d} {tag}" for number in range(1, OLDER + 1)]
    events = [bob.send_text(room, text) for text in words]
    t.wait("the newest message shown in the transcript", lambda: words[-1] in shown_frames(read(app), [words[-1]]), 60)
    other = bob.create_room(f"Elsewhere {tag}", invite=[alice.user_id])
    alice.join(other)
    steps.wait_shows_anywhere(t, app, f"Elsewhere {tag}", 30)
    before = settled(t, app, "before the deletion")
    first = transcript_placement(before)
    t.check(first is not None and first["off"] == 0,
            f"before the deletion the transcript's table has {first['off'] if first else '?'} of "
            f"{first['loaded'] if first else '?'} loaded row views off their rows")
    shown = sorted(shown_frames(before, words), key=words.index)
    t.check(words[DELETED - 1] not in shown and words[-1] in shown,
            f"the message deleted, “{words[DELETED - 1]}”, is out of sight above the rows on screen ({shown[0]} to "
            f"{shown[-1]})")

    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/redact/{matrix.quote(events[DELETED - 1])}/"
             f"{uuid.uuid4().hex}", {"reason": "row B31"})
    # Sync is ordered: once a message bob sends afterwards in another conversation shows, the deletion reached the app.
    anchor = f"after the deletion {secrets.token_hex(3)}"
    bob.send_text(other, anchor)
    steps.wait_shows_anywhere(t, app, anchor, 60)
    after = settled(t, app, "after the deletion")
    problems, summary = judge(before, after, shown)
    t.note(f"the deletion of “{words[DELETED - 1]}”: {summary}")
    if problems:
        raise Fail(" | ".join(problems))
    t.check(True, "after a deletion more than a screen above the end, every row view of the transcript is on its row and "
                  "the messages on screen did not move")


def settled(t: Row, app: kit.App, what: str) -> List[Dict[str, Any]]:
    """The rows once two reads QUIET seconds apart give the same frames and placement (the update has settled)."""
    state: Dict[str, Any] = {"last": None, "since": time.monotonic()}

    def same() -> Optional[List[Dict[str, Any]]]:
        lines = read(app)
        key = [(line.get("label"), line.get("frame"), line.get("off"), line.get("largest")) for line in lines]
        if key != state["last"]:
            state["last"], state["since"] = key, time.monotonic()
            return None
        return lines if time.monotonic() - state["since"] >= QUIET else None

    return t.wait(f"the window's rows to settle {what}", same, 30, interval=0.3)
