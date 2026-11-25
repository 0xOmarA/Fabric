"""H21. Typing in the search field never makes the suggestions panel flicker (the owner's report, in his words: "typing in
search makes the little thing that appears keep flicking with each letter"; search-people-from-the-directory).

alice has a conversation named "Planning <tag>". The row types its name into the toolbar's search field letter by
letter ("P", "Pl", … "Planning", each set through Accessibility as the field's whole value, 0.15 s apart, as a person
types; the copy never comes forward) while the app reads, at every tick of a 60 Hz timer (`axdrive rows-record`, the
rate of a test copy's frames), the search suggestions panel it shows: each row with the row role, its label and its
frame in the window, whichever panel the copy shows (today's or the new one; both name their list "Search
suggestions"). The judgement, at every tick after the first that shows the panel's rows, until 1 s after the last
letter:

1. the panel shows and holds rows: never a hidden or empty panel between letters;
2. a row whose label is the same on two ticks in a row stands where it stood (within half a point), except when the
   first letter replaces the empty-focus layout with the query and its results in one frame;
3. a row shown on two ticks is shown on every tick between them: no row drops out for a frame and comes back.

The first transition from the blank field is sampled in several recordings. The same room must be visible at the
start of each recording. One recording can miss a short dropout between two timer ticks.
A row whose words change with the letter (the query row, "Pl, Search messages, conversations and files") is a new row
to the judgement, and the old one may go. What it cannot see: anything between two ticks; a tick reads the views as
they are for the next frame, not the screen.

Then one click outside the open suggestions closes them (the owner's report of 2026-11-24: a click in the gap between
the message box and the list pane, and in most places, left them open). With “Planning” typed and the suggestions
shown, a real click posted to the copy's own process in the gap between the list pane's row and the message box, at the
box's height, closes them, keeps “Planning” in the field and leaves “Planning <tag>” open; typed again, a real click
on the conversation “Budget <tag>” in the list closes them and opens that conversation with the same one click.
"""

from __future__ import annotations

import json
import time
from typing import Any, Dict, List, Optional, Tuple

import backends
import kit
import rows_h as h
import steps
from kit import Fail, Row, row
from search_rows import setup

# How far a row may move between two ticks and still stand where it stood: rounding of a frame to a tenth of a point.
STILL = 0.5


def record(app: kit.App, action: str) -> List[Dict[str, Any]]:
    """Starts the app's per-frame read, or stops it and returns its ticks (`axdrive rows-record`, in-app)."""
    if app.socket is None:
        raise kit.SetupError("the per-frame read is in-app: it needs a process the row launched")
    result = app.ax("rows-record", action, check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the app's per-frame read ({action}): {result.stderr.strip()}")
    step = "the search panel's rows read in-app at every frame"
    if step not in app.row.in_app_steps:
        app.row.in_app_steps.append(step)
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def panel_rows(tick: Dict[str, Any]) -> List[Tuple[str, List[float]]]:
    """The rows the tick's suggestions panels show, as (label, frame)."""
    if "panels" not in tick:
        raise Fail(f"tick {tick.get('tick')} carries no panels: the copy's driver does not read the search panel per tick")
    return [(r.get("label", ""), r.get("frame", [])) for p in tick["panels"] for r in p.get("rows", [])]


def judge_typing(ticks: List[Dict[str, Any]], first_letter: Optional[str] = None) -> Tuple[List[str], str]:
    """The ticks of a word typed letter by letter: from the first tick that shows panel rows, every tick shows some; a
    label on two ticks in a row keeps its frame; a label shown on two ticks is shown on every tick between. Returns the
    problems (at most eight) and a summary."""
    problems: List[str] = []
    shown = [(tick, panel_rows(tick)) for tick in ticks]
    start = next((i for i, (_, rows) in enumerate(shown) if rows), None)
    if start is None:
        return [f"no tick of {len(ticks)} shows the suggestions panel with a row"], f"{len(ticks)} ticks; no panel rows"
    first_typed = None
    if first_letter is not None:
        first_queries = {f"Search for {first_letter}", f"{first_letter}, Search messages, conversations and files"}
        first_typed = next((i for i, (_, rows) in enumerate(shown)
                            if any(label.translate(kit.NAME_MARKS) in first_queries for label, _ in rows)), None)
        if first_typed is None:
            problems.append(f"no tick shows the query row for the first letter “{first_letter}”")
    seen_at: Dict[str, List[int]] = {}
    for i in range(start, len(shown)):
        tick, rows = shown[i]
        when = f"tick {tick['tick']} ({tick['at']:.3f} s)"
        if not rows:
            problems.append(f"{when}: the panel shows no row (hidden or empty between letters)")
        for label, _ in rows:
            seen_at.setdefault(label, []).append(i)
        if i > start and i != first_typed:
            before = dict(shown[i - 1][1])
            for label, frame in rows:
                old = before.get(label)
                if old and frame and any(abs(a - b) > STILL for a, b in zip(old, frame)):
                    problems.append(f"{when}: “{label[:50]}” moved from {old} to {frame} with its words unchanged")
    for label, indices in seen_at.items():
        missing = [shown[i][0]["tick"] for i in range(indices[0], indices[-1] + 1) if i not in indices]
        if missing:
            problems.append(f"“{label[:50]}” dropped out on tick(s) {missing[:5]} and came back")
    first = shown[start][0]
    summary = (f"{len(ticks)} ticks; the panel's rows from tick {first['tick']} ({first['at']:.3f} s); "
               f"{len(seen_at)} different row label(s); at most {max(len(r) for _, r in shown[start:])} rows at once")
    return problems[:8], summary


def type_on_ticks(app: kit.App, text: str) -> List[Dict[str, Any]]:
    """Records one transition from the blank field, through each prefix of `text` and its final settled panel."""
    record(app, "start")
    try:
        for end in range(1, len(text) + 1):
            app.set(h.SEARCH_FIELD, text[:end])
            time.sleep(0.15)
        time.sleep(1.0 if len(text) > 1 else 0.15)
    finally:
        ticks = record(app, "stop")
    return ticks


def type_into_open_suggestions(t: Row, app: kit.App, text: str) -> None:
    """Gives the toolbar's search field the keyboard, sets `text` through Accessibility and waits for the suggestions."""
    app.ax("focus", h.SEARCH_FIELD, check=False)
    app.set(h.SEARCH_FIELD, text)
    t.wait(f"the suggestions under the search field for “{text}”", lambda: h.suggestion_rows(app), 10)


def search_text(app: kit.App) -> str:
    """What the toolbar's search field holds."""
    field = app.find(role="AXTextField", label="fabric.toolbar.search")
    return str((field or {}).get("value") or "")


def closes_on_a_click_outside(t: Row, app: kit.App, alice: Any, bob: Any, tag: str) -> None:
    """One real click outside the open suggestions closes them, keeps the typed text, and does its own work."""
    shown_name, other_name = f"Planning {tag}", f"Budget {tag}"
    other = bob.create_room(other_name, invite=[alice.user_id])
    alice.join(other)
    app.wait_for(f"the conversation list to hold “{other_name}”", 60, role="AXCell", label=other_name)
    window = t.wait("the copy's window", lambda: next(
        (n for n in app.tree(1) if n.get("role") == "AXWindow" and n.get("frame")), None), 10)
    wx, wy = window["frame"][0], window["frame"][1]
    type_into_open_suggestions(t, app, "Planning")
    cell = app.wait_for(f"the list's row of “{shown_name}”", 10, role="AXCell", label=shown_name)
    box = app.wait_for("the message box", 10, role="AXTextArea", label=f"Message {shown_name}")
    cx, _, cw, _ = cell["frame"]
    bx, by, _, bh = box["frame"]
    gap = ((cx + cw + bx) / 2 - wx, by + bh / 2 - wy)
    t.note(f"the gap's point {gap} from the window's top-left: between the list's row (right edge {cx + cw:.0f}) and the "
           f"message box's text (left edge {bx:.0f}), at the box's height")
    app.click(f"path={window['path']}", at=gap)
    t.wait("the suggestions to close after one click in the gap", lambda: not h.suggestion_rows(app), 5)
    kept = search_text(app)
    t.check(kept == "Planning", f"the field keeps the typed text after the click in the gap: “{kept}”")
    steps.wait_open(t, app, shown_name, 5)
    type_into_open_suggestions(t, app, "Planning")
    app.click(f"role=AXCell;label={other_name}")
    t.wait("the suggestions to close after one click on a conversation in the list", lambda: not h.suggestion_rows(app), 5)
    steps.wait_open(t, app, other_name, 10)
    kept = search_text(app)
    t.check(kept == "Planning", f"the field keeps the typed text after the click on “{other_name}”: “{kept}”")


@row("H21", "Typing in the search field never makes the suggestions panel flicker", unlocked=True)
def h21(t: Row) -> None:
    app, alice, bob, room, tag, extra = setup(t)
    word = "Planning"
    room_name = f"{word} {tag}"
    app.wait_for("the toolbar search field", 30, role="AXTextField", label="fabric.toolbar.search")
    app.ax("focus", h.SEARCH_FIELD, check=False)
    problems: List[str] = []
    summaries = []
    with (t.folder / "ticks.jsonl").open("w", encoding="utf-8") as evidence:
        # A single transition can fit between two ticks. Repeat the blank-to-first-letter transition with the same
        # room already visible each time. The first recording also checks the rest of the word as it is typed.
        for attempt in range(1, 9):
            app.set(h.SEARCH_FIELD, "")
            t.wait(f"the blank-field panel to show “{room_name}” before recording", lambda: any(
                kit.named(node, room_name) for node in h.suggestion_rows(app)), 10)
            ticks = type_on_ticks(app, word if attempt == 1 else word[0])
            for tick in ticks:
                evidence.write(json.dumps(dict(tick, attempt=attempt)) + "\n")
            found, summary = judge_typing(ticks, first_letter=word[0])
            summaries.append(summary)
            if ticks and not any(label.translate(kit.NAME_MARKS) == room_name for label, _ in panel_rows(ticks[0])):
                found.append(f"“{room_name}” was missing on the first tick before typing")
            if found:
                problems.extend(found)
                break
    t.note(f"{len(summaries)} recording(s) typing “{word}” and its first letter: {summaries}; "
           f"ticks kept in {t.folder / 'ticks.jsonl'}")
    if problems:
        raise Fail(" | ".join(problems))
    closes_on_a_click_outside(t, app, alice, bob, tag)
