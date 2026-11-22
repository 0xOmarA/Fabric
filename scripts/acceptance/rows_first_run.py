"""The first-run rows (the owner's reports of 2026-11-22, section S1): a fresh sign-in on the first-run account of
`first_run_account.py` (150 conversations, 40 direct, histories up to 30,000 messages), then every sampled
conversation selected in turn and timed from the select to its first messages in the transcript.

S1 times each conversation and reads, for each, what the window did: shown within a second; shown later (how long);
shown and then gone again (fault b); still empty after the wait (fault a, then whether a second select shows it); a
"Load missing messages" button in its transcript (fault c). It prints one line per conversation and a summary; it
fails when a conversation is never shown, when shown messages vanish, or when the median time is over a second.

A message's row is known by its text: every seeded body starts with `FR <room index> #<n>`; an encrypted room's rows
are the app's "can't read yet" rows (`ENCRYPTED_TEXTS`). The first select of the run waits for the first sync's
listing of the conversation; each later select starts after the previous conversation was read.

    scripts/acceptance.sh --only S1 --instance <n>
    S1_SAMPLE=all scripts/acceptance.sh --only S1 --instance <n>     # every one of the 150, not the sample
"""

from __future__ import annotations

import json
import os
import statistics
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

import first_run_account
import kit
import matrix
import rows_h as h
import steps
from kit import Fail, Row, row

# The texts of an encrypted message the device holds no key for (Localization/en.strings, timelineUndecryptable*,
# timelineAwaitingDecryption).
ENCRYPTED_TEXTS = ("Unable to decrypt", "Waiting for this message", "Sent before you signed in",
                   "hasn't received this message's key")
GAP_BUTTON = "Load missing messages"
# How long a conversation may take before it counts as slow, and before it counts as empty.
SHOWN_BOUND = 1.0
EMPTY_BOUND = 15.0
# How long shown messages are watched for vanishing.
STAY_WATCH = 3.0


def first_run_server(t: Row) -> Tuple[kit.Server, Dict[str, Any]]:
    """The row's own tuwunel on an APFS clone of the cached first-run account (filled first if no run has)."""
    db, manifest = first_run_account.cached(t.folder / "fill", t.instance.port_base + 9, t.note)
    t.note(f"first-run account: {len(manifest['conversations'])} conversations "
           f"({sum(c['kind'] == 'direct' for c in manifest['conversations'])} direct, "
           f"{sum(c['encrypted'] for c in manifest['conversations'])} encrypted), {manifest['messages']} messages; "
           f"filled once in {manifest['fill_seconds']} s")
    server = kit.Server(t.folder / f"server{len(t.servers)}", t.instance.port_base + len(t.servers))
    server.folder.mkdir(parents=True, exist_ok=True)
    kit.run(["/bin/cp", "-cR", str(db), str(server.folder / "db")], timeout=600)
    t.servers.append(server.start())
    return server, manifest


def main_user(server: kit.Server, manifest: Dict[str, Any]) -> matrix.User:
    u = manifest["users"][manifest["main"]]
    return matrix.User(server.url, u["user_id"], u["password"], u["token"], u["device_id"])


def sample(manifest: Dict[str, Any]) -> List[Dict[str, Any]]:
    """The conversations the row opens: the 30 newest (as a person starts at the top of the list), the three huge ones,
    and every tenth older one; `S1_SAMPLE=all` opens all 150, `S1_SAMPLE=<n>` the first n of the sample."""
    conversations = manifest["conversations"]
    if os.environ.get("S1_SAMPLE") == "all":
        return list(conversations)
    chosen = conversations[:30] + [c for c in conversations[30:] if c["index"] % 10 == 0]
    wanted = os.environ.get("S1_SAMPLE", "")
    return chosen[:int(wanted)] if wanted.isdigit() else chosen


def messages_shown(texts: List[str], c: Dict[str, Any]) -> int:
    """How many of the transcript's texts are messages of conversation `c`."""
    own = f"{first_run_account.PREFIX} {c['index']:03d} #"
    if c["encrypted"]:
        return sum(1 for x in texts if any(e in x for e in ENCRYPTED_TEXTS))
    return sum(1 for x in texts if own in x)


class Reading:
    """What one conversation did from its select."""

    def __init__(self, c: Dict[str, Any]):
        self.c = c
        self.shown_after: Optional[float] = None
        self.count = 0
        self.vanished = False
        self.gap_button = False
        self.reselect_after: Optional[float] = None
        self.reads = 0
        self.way = ""
        self.seen = ""

    def line(self) -> str:
        c = self.c
        kind = ("DM" if c["kind"] == "direct" else "room") + (" enc" if c["encrypted"] else "")
        when = f"{self.shown_after:.2f} s" if self.shown_after is not None else "never"
        notes = []
        if self.vanished:
            notes.append("VANISHED after being shown")
        if self.gap_button:
            notes.append("load-missing button")
        if self.shown_after is None:
            notes.append("EMPTY" + (f", shown {self.reselect_after:.2f} s after a second select"
                                    if self.reselect_after is not None else ", a second select did not help")
                         + f"; the window: {self.seen}")
        elif self.shown_after > SHOWN_BOUND:
            notes.append("SLOW")
        return (f"{c['index']:3d} {kind:9s} {c['messages']:6d} msgs  first rows {when:>8s} ({self.count} rows, "
                f"{self.reads} reads, by {self.way})  {'; '.join(notes)}")


def sidebar_parts(tree: List[Dict[str, Any]]) -> Tuple[str, Optional[str]]:
    """The scroll area of the conversation list (the one holding the account's cells) and its vertical scroll bar."""
    cell = next((n for n in tree if n["role"] == "AXCell"
                 and (n.get("title") or n.get("description") or "").startswith(first_run_account.PREFIX + " ")), None)
    if cell is None:
        raise Fail("the conversation list exposes no cell of the account")
    path = cell["path"]
    while "/" in path:
        path = path.rsplit("/", 1)[0]
        node = next((n for n in tree if n["path"] == path), None)
        if node and node["role"] == "AXScrollArea":
            bars = [n for n in tree if n["role"] == "AXScrollBar" and n["path"].rsplit("/", 1)[0] == path]
            return path, (bars[-1]["path"] if bars else None)
    raise Fail("the conversation list is not inside a scroll area")


def cell_of(app: kit.App, name: str) -> Optional[Dict[str, Any]]:
    """The conversation list's cell of `name` while the list draws it."""
    return app.find(role="AXCell", label=name, quick=True)


def opener(t: Row, app: kit.App, name: str) -> Tuple[str, Callable[[], None]]:
    """How to open `name` now, prepared so the act itself is one Accessibility call: its cell in the conversation
    list when the list draws it (the list gives Accessibility only the cells it draws), else the conversation's
    suggestion under the toolbar search field, as a person types its name."""
    if cell_of(app, name):
        return "list", lambda: app.select(f"role=AXCell;label={name}")
    rows = h.type_query(t, app, name)
    row = next((r for r in rows if name in h.labels(r) and not h.labels(r).startswith("Search for")), None)
    if row is None:
        raise Fail(f"neither the list nor the search suggestions offer “{name}” ({[h.labels(r) for r in rows]})")
    if "AXPress" in (row.get("actions") or []):
        return "suggestion", lambda: app.press(h.named_selector(row))
    return "suggestion", lambda: app.select(h.named_selector(row))


def uptime_ns() -> int:
    """CLOCK_UPTIME_RAW, the clock the copy stamps its suite report with."""
    return time.clock_gettime_ns(time.CLOCK_UPTIME_RAW)


class Report:
    """The copy's suite report (`FABRIC_APP_REPORT`): one JSON line per milestone. `rows(room, since)` are the
    `transcriptRows` lines of `room` stamped at or after `since`: the main transcript's count of message rows crossing
    zero, as the copy saw it."""

    def __init__(self, path: Path):
        self.path = path

    def lines(self) -> List[Dict[str, Any]]:
        if not self.path.exists():
            return []
        found = []
        for line in self.path.read_text().splitlines():
            try:
                found.append(json.loads(line))
            except ValueError:
                continue
        return found

    def rows(self, room: str, since: int) -> List[Tuple[int, int]]:
        return [(int(line["uptimeNanoseconds"]), int(line["messages"])) for line in self.lines()
                if line.get("event") == "transcriptRows" and line.get("room") == room
                and int(line["uptimeNanoseconds"]) >= since]


def time_open(t: Row, app: kit.App, report: Report, c: Dict[str, Any]) -> Reading:
    """Opens `c` and reads the copy's report until its transcript shows message rows (or `EMPTY_BOUND` passes), then
    watches `STAY_WATCH` seconds for them to go again. The time is the copy's own, from just before the open to the
    report's line; one read of the window afterwards checks the header and looks for a load-missing button."""
    reading = Reading(c)
    name, room = c["name"], c["room_id"]
    reading.way, act = opener(t, app, name)
    started = uptime_ns()
    act()
    deadline = time.monotonic() + EMPTY_BOUND
    while time.monotonic() < deadline:
        shown = [(stamp, count) for stamp, count in report.rows(room, started) if count > 0]
        reading.reads += 1
        if shown:
            reading.shown_after = (shown[0][0] - started) / 1e9
            reading.count = shown[0][1]
            break
        time.sleep(0.05)
    if reading.shown_after is not None:
        time.sleep(STAY_WATCH)
        lines = report.rows(room, started)
        first = next(i for i, (_, count) in enumerate(lines) if count > 0)
        reading.vanished = any(count == 0 for _, count in lines[first + 1:])
        seen = steps.conversation(app)
        reading.gap_button = any(GAP_BUTTON in x for x in seen.texts)
        if not seen.is_of(name):
            reading.seen = f"another conversation is open: {seen.describe()}"
        return reading
    seen = steps.conversation(app)
    reading.gap_button = any(GAP_BUTTON in x for x in seen.texts)
    reading.seen = seen.describe()
    # Empty: open another conversation and this one again, as the owner did.
    other = first_run_account.PREFIX + (" room 000" if c["index"] != 0 else " room 003")
    _, act_other = opener(t, app, other)
    act_other()
    time.sleep(0.5)
    _, act = opener(t, app, name)
    again = uptime_ns()
    act()
    deadline = time.monotonic() + EMPTY_BOUND
    while time.monotonic() < deadline:
        shown = [stamp for stamp, count in report.rows(room, again) if count > 0]
        if shown:
            reading.reselect_after = (shown[0] - again) / 1e9
            break
        time.sleep(0.1)
    return reading


@row("S1", "Conversations open with their messages at once after a fresh sign-in on a large account", unlocked=True)
def s1(t: Row) -> None:
    server, manifest = first_run_server(t)
    user = main_user(server, manifest)
    report = Report(t.folder / "suite-report.jsonl")
    app = t.launch(extra_env={"FABRIC_APP_REPORT": str(report.path)})
    steps.sign_in(t, app, server, user)
    signed_in = time.monotonic()
    chosen = sample(manifest)
    t.wait("the conversation list to show the account's conversations", lambda: sidebar_parts(app.tree()), 120)
    t.note(f"the list shows the account's conversations {time.monotonic() - signed_in:.1f} s after the first-run pages")
    readings: List[Reading] = []
    for c in chosen:
        try:
            reading = time_open(t, app, report, c)
        except Fail as missing:
            t.note(f"{c['index']}: {missing}")
            continue
        readings.append(reading)
        t.note(reading.line())
        print(f"    S1 {reading.line()}", flush=True)
    shown = [r.shown_after for r in readings if r.shown_after is not None]
    empty = [r for r in readings if r.shown_after is None]
    vanished = [r for r in readings if r.vanished]
    slow = [r for r in readings if r.shown_after is not None and r.shown_after > SHOWN_BOUND]
    gaps = [r for r in readings if r.gap_button]
    median = statistics.median(shown) if shown else float("inf")
    t.note(f"{len(readings)} conversations opened from {time.monotonic() - signed_in:.0f} s after sign-in: median "
           f"{median:.2f} s, slowest {max(shown, default=0):.2f} s, over {SHOWN_BOUND:g} s: {len(slow)}, empty after "
           f"{EMPTY_BOUND:g} s: {len(empty)}, vanished: {len(vanished)}, load-missing buttons: {len(gaps)} (times are "
           f"the copy's own, from the open to its transcript's first message rows)")
    t.check(not empty, f"every conversation showed its messages within {EMPTY_BOUND:g} s of its select "
            f"(empty: {[r.c['index'] for r in empty]})")
    t.check(not vanished, f"no conversation's shown messages vanished (vanished: {[r.c['index'] for r in vanished]})")
    t.check(median <= SHOWN_BOUND, f"the median conversation shows its messages within {SHOWN_BOUND:g} s "
            f"(median {median:.2f} s)")
