"""K29: the dates stay in place when the conversation changes (the owner's report of 2026-11-24: "look at how the dates
just jump around when I go from one channel to another"; DECISIONS "Motion").

The row seeds two rooms: "Dates long", forty messages, so its newest screen has today's divider scrolled above the top
(the pinned date stands for it), and "Dates short", three messages, so its divider shows in the list. alice signs in at
1200 x 800 and opens the long one. Then she chooses the short one in the list through Accessibility, and back, while
the app reads its window at every tick of its 60 Hz timer (`axdrive rows-record`: the transcript's rows, the list's
conversation rows with their selected look, and every date pill with its words, frame, opacity and whether an animation
runs on it; under the picture the window lays over the pane while it switches, the rows of that picture). Over the
ticks from the choice until a second after it fails when:
(a) in a tick, the list's selected row is not the conversation whose rows the pane shows;
(b) in a tick, two date pills share a line;
(c) a date pill is drawn at an opacity under 1 or with an animation running;
(d) any tick after the first with the new conversation's rows, up to half a second after it, differs from the last of
    them in its date pills.
Read only; nothing comes to the front.

    scripts/acceptance.sh --only K29 --instance <n>
"""

from __future__ import annotations

import time
from typing import Any, Dict, List, Optional, Tuple

import kit
import rows_b30 as b30
import steps
from kit import Row, row

LONG, SHORT = "Dates long", "Dates short"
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


def judge(ticks: List[Dict[str, Any]], new: str) -> Tuple[List[str], str]:
    """(a) to (d) over the recorded ticks of a switch to the room `new`."""
    problems: List[str] = []
    for tick in ticks:
        at = tick.get("at")
        if selected(tick) and shown(tick) and selected(tick) != shown(tick):
            problems.append(f"at {at} s the list selects {selected(tick)} while the pane shows {shown(tick)}")
        drawn = pills(tick)
        for upper, lower in zip(drawn, drawn[1:]):
            if upper[1][1] + upper[1][3] > lower[1][1] + 0.5:
                problems.append(f"at {at} s two dates share a line: {upper[0]} and {lower[0]}")
        for pill in drawn:
            if pill[2] != "opacity 100%" or pill[3]:
                problems.append(f"at {at} s the date {pill[0]} is not at rest ({pill[2]}{', animating' if pill[3] else ''})")
    first = next((i for i, tick in enumerate(ticks) if shown(tick) == [new]), None)
    if first is None:
        return problems + [f"the new conversation's rows never showed in {len(ticks)} ticks"], f"{len(ticks)} ticks, never the new rows"
    start = float(ticks[first].get("at", 0))
    window = [tick for tick in ticks[first:] if float(tick.get("at", 0)) <= start + 0.5]
    final = pills(window[-1])
    for tick in window:
        if pills(tick) != final:
            problems.append(f"at {tick.get('at')} s the dates were {pills(tick)}, then {final}")
            break
    return problems, f"{len(ticks)} ticks; new rows from {start:.3f} s; dates then {[p[0] for p in final]}"


@row("K29", "The dates stay in place when the conversation changes", unlocked=True)
def k29(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    rooms = {}
    for name, count in ((LONG, 40), (SHORT, 3)):
        room = alice.create_room(name, invite=[bob.user_id])
        bob.join(room)
        for index in range(count):
            bob.send_text(room, f"{name} message {index + 1:02d}")
        rooms[name] = room
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.wait_shows_anywhere(t, app, SHORT, 60)
    t.note(app.resize(1200, 800))
    time.sleep(1.0)
    app.select(f"role=AXCell;label={LONG}")
    steps.wait_open(t, app, LONG, 30)
    steps.wait_transcript_shows(t, app, LONG, f"{LONG} message 40", 30)
    time.sleep(1.0)
    problems: List[str] = []
    for target in (SHORT, LONG):
        b30.record(app, "start")
        time.sleep(0.2)
        app.select(f"role=AXCell;label={target}")
        time.sleep(1.2)
        ticks = b30.record(app, "stop")
        found, account = judge(ticks, rooms[target])
        t.note(f"to {target}: {account}")
        problems += [f"to {target}: {p}" for p in found]
        steps.wait_transcript_shows(t, app, target, f"{target} message", 30)
        time.sleep(0.5)
    t.check(not problems, "the list's selection and the conversation change in one frame, and every date is in place and at rest in it"
            + ("" if not problems else ": " + "; ".join(problems[:12])))
