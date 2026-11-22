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

import os
import statistics
import time
from typing import Any, Dict, List, Optional, Tuple

import first_run_account
import kit
import matrix
import steps
from kit import Fail, Row, row

# The texts of an encrypted message the device holds no key for (Localization/en.strings, timelineUndecryptable*,
# timelineAwaitingDecryption).
ENCRYPTED_TEXTS = ("Unable to decrypt this message", "Waiting for this message", "Sent before you signed in",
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
    and every tenth older one; `S1_SAMPLE=all` opens all 150."""
    conversations = manifest["conversations"]
    if os.environ.get("S1_SAMPLE") == "all":
        return list(conversations)
    chosen = conversations[:30] + [c for c in conversations[30:] if c["index"] % 10 == 0]
    return chosen


def messages_shown(texts: List[str], c: Dict[str, Any]) -> int:
    """How many of the transcript's texts are messages of conversation `c`."""
    own = f"{first_run_account.PREFIX} {c['index']:03d} #"
    if c["encrypted"]:
        return sum(1 for x in texts if any(e in x for e in ENCRYPTED_TEXTS))
    return sum(1 for x in texts if x.startswith(own))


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
                                    if self.reselect_after is not None else ", a second select did not help"))
        elif self.shown_after > SHOWN_BOUND:
            notes.append("SLOW")
        return (f"{c['index']:3d} {kind:9s} {c['messages']:6d} msgs  first rows {when:>8s} ({self.count} rows, "
                f"{self.reads} reads)  {'; '.join(notes)}")


def time_open(t: Row, app: kit.App, c: Dict[str, Any]) -> Reading:
    """Selects `c` and reads the transcript until its messages show (or `EMPTY_BOUND` passes), then watches them for
    `STAY_WATCH` seconds."""
    reading = Reading(c)
    name = c["name"]
    started = time.monotonic()
    app.select(f"role=AXCell;label={name}")
    deadline = started + EMPTY_BOUND
    while time.monotonic() < deadline:
        seen = steps.conversation(app)
        reading.reads += 1
        if seen.is_of(name):
            count = messages_shown(seen.texts, c)
            reading.gap_button = reading.gap_button or any(GAP_BUTTON in x for x in seen.texts)
            if count > 0:
                reading.shown_after = time.monotonic() - started
                reading.count = count
                break
        time.sleep(0.05)
    if reading.shown_after is not None:
        until = time.monotonic() + STAY_WATCH
        while time.monotonic() < until:
            seen = steps.conversation(app)
            reading.gap_button = reading.gap_button or any(GAP_BUTTON in x for x in seen.texts)
            if seen.is_of(name) and messages_shown(seen.texts, c) == 0:
                reading.vanished = True
                break
            time.sleep(0.2)
        return reading
    # Empty: select another conversation and this one again, as the owner did.
    other = "role=AXCell;label=" + (first_run_account.PREFIX + " room 000" if c["index"] != 0 else "FR room 003")
    app.select(other)
    time.sleep(0.5)
    again = time.monotonic()
    app.select(f"role=AXCell;label={name}")
    while time.monotonic() < again + EMPTY_BOUND:
        seen = steps.conversation(app)
        if seen.is_of(name) and messages_shown(seen.texts, c) > 0:
            reading.reselect_after = time.monotonic() - again
            break
        time.sleep(0.1)
    return reading


@row("S1", "Conversations open with their messages at once after a fresh sign-in on a large account", unlocked=True)
def s1(t: Row) -> None:
    server, manifest = first_run_server(t)
    user = main_user(server, manifest)
    app = t.launch()
    steps.sign_in(t, app, server, user)
    signed_in = time.monotonic()
    chosen = sample(manifest)
    newest = manifest["conversations"][0]["name"]
    steps.wait_listed(t, app, newest, timeout=120)
    t.note(f"the list holds the newest conversation {time.monotonic() - signed_in:.1f} s after the first-run pages")
    readings: List[Reading] = []
    for c in chosen:
        try:
            steps.wait_listed(t, app, c["name"], timeout=120)
        except Fail as missing:
            t.note(f"{c['index']}: not listed: {missing}")
            continue
        reading = time_open(t, app, c)
        readings.append(reading)
        t.note(reading.line())
    shown = [r.shown_after for r in readings if r.shown_after is not None]
    empty = [r for r in readings if r.shown_after is None]
    vanished = [r for r in readings if r.vanished]
    slow = [r for r in readings if r.shown_after is not None and r.shown_after > SHOWN_BOUND]
    gaps = [r for r in readings if r.gap_button]
    median = statistics.median(shown) if shown else float("inf")
    t.note(f"{len(readings)} conversations opened from {time.monotonic() - signed_in:.0f} s after sign-in: median "
           f"{median:.2f} s, slowest {max(shown, default=0):.2f} s, over {SHOWN_BOUND:g} s: {len(slow)}, empty after "
           f"{EMPTY_BOUND:g} s: {len(empty)}, vanished: {len(vanished)}, load-missing buttons: {len(gaps)} (each read of "
           f"the window through Accessibility takes part of the time measured)")
    t.check(not empty, f"every conversation showed its messages within {EMPTY_BOUND:g} s of its select "
            f"(empty: {[r.c['index'] for r in empty]})")
    t.check(not vanished, f"no conversation's shown messages vanished (vanished: {[r.c['index'] for r in vanished]})")
    t.check(median <= SHOWN_BOUND, f"the median conversation shows its messages within {SHOWN_BOUND:g} s "
            f"(median {median:.2f} s)")
