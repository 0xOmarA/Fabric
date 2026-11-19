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

A row whose words change with the letter (the query row, "Pl, Search messages, conversations and files") is a new row
to the judgement, and the old one may go. What it cannot see: anything between two ticks; a tick reads the views as
they are for the next frame, not the screen.
"""

from __future__ import annotations

import json
import time
from typing import Any, Dict, List, Optional, Tuple

import backends
import kit
import rows_h as h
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


@row("H21", "Typing in the search field never makes the suggestions panel flicker", unlocked=True)
def h21(t: Row) -> None:
    app, alice, bob, room, tag, extra = setup(t)
    word = "Planning"
    app.wait_for("the toolbar search field", 30, role="AXTextField", label="fabric.toolbar.search")
    app.ax("focus", h.SEARCH_FIELD, check=False)
    record(app, "start")
    try:
        for end in range(1, len(word) + 1):
            app.set(h.SEARCH_FIELD, word[:end])
            time.sleep(0.15)
        time.sleep(1.0)
    finally:
        ticks = record(app, "stop")
    (t.folder / "ticks.jsonl").write_text("\n".join(json.dumps(tick) for tick in ticks))
    problems, summary = judge_typing(ticks, first_letter=word[0])
    last = next((panel_rows(tick) for tick in reversed(ticks) if panel_rows(tick)), [])
    t.note(f"typing “{word}” letter by letter: {summary}; the panel ends with {[label[:40] for label, _ in last]}; "
           f"ticks kept in {t.folder / 'ticks.jsonl'}")
    if problems:
        raise Fail(" | ".join(problems))
