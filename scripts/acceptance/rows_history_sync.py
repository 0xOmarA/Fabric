"""The history sync row (the owner's reports of 2026-11-22, section S2): a fresh sign-in on the first-run account of
`first_run_account.py` (150 conversations, 102,060 messages) with the history sync on, measured from outside.

S2 reads the app's account store read-only every two seconds and records, from the sign-in: when every conversation
holds at least 200 messages (or all of its history, if shorter), when every conversation holds all of its history (its
main timeline has no gap), and the messages a second stored. While the sync runs it opens conversations as a person
would (the 30 newest, the three huge ones and every tenth older one, timed by S1's `time_open`), measures the window's
responsiveness (the copy's own frame watch, and the round trip of Accessibility requests, which the app answers on its
main thread: a typing-latency stand-in, since no row may post a keystroke), and at the end the bytes on disk per
stored message.

It fails when a conversation opened during the sync shows nothing, when shown messages vanish, when the copy's time from
navigating to a conversation to drawing its messages is over half a second at the median, or when not every
conversation reached 200 messages within `S2_RECENT_BOUND` seconds (default 600). Frame times, Accessibility round
trips, live-message times and bytes on disk are reported, never gating (a busy machine is not evidence).

    scripts/acceptance.sh --only S2 --instance <n>
    S2_FETCH=off scripts/acceptance.sh --only S2 --instance <n>      # the same with the sync off, for comparison
    S2_TIMEOUT=3600 scripts/acceptance.sh --only S2 --instance <n>   # wait longer for "everything on the device"
"""

from __future__ import annotations

import os
import sqlite3
import statistics
import threading
import time
from datetime import datetime
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import rows_first_run
import rows_i1_i3
import steps
from kit import Row, row

RECENT = 200
# How long the copy may take from navigating to a conversation to drawing its stored messages, at the median.
ROWS_BOUND = 0.5
PER_ROOM_SQL = """
SELECT s.room_nid, COALESCE(SUM(ti.kind = 1), 0), COALESCE(SUM(ti.kind = 2), 0)
FROM timeline_sequence AS s
JOIN room_meta AS m ON m.room_nid = s.room_nid
LEFT JOIN timeline_item AS ti ON ti.sequence_id = s.sequence_id
WHERE s.role = 1 AND m.own_membership = 1
GROUP BY s.room_nid
"""


class Sample:
    """One reading of the store."""

    def __init__(self, at: float, rooms: List[Tuple[int, int, int]]):
        self.at = at
        self.rooms = len(rooms)
        self.messages = sum(r[1] for r in rooms)
        self.recent = sum(1 for r in rooms if r[1] >= RECENT or r[2] == 0)
        self.complete = sum(1 for r in rooms if r[2] == 0)


def read_rooms(store: Path) -> Optional[List[Tuple[int, int, int]]]:
    try:
        connection = sqlite3.connect(f"file:{store}?mode=ro", uri=True, timeout=2)
        try:
            return [(int(a), int(b), int(c)) for a, b, c in connection.execute(PER_ROOM_SQL).fetchall()]
        finally:
            connection.close()
    except sqlite3.Error:
        return None


class StoreWatch:
    """Reads the store every two seconds on a thread of its own until stopped."""

    def __init__(self, t: Row, start: float):
        self.t, self.start = t, start
        self.samples: List[Sample] = []
        self.stop = threading.Event()
        self.lock = threading.Lock()
        self.thread = threading.Thread(target=self.run, daemon=True)

    def run(self) -> None:
        while not self.stop.is_set():
            stores = self.t.stores()
            rooms = read_rooms(stores[0]) if stores else None
            if rooms:
                with self.lock:
                    self.samples.append(Sample(time.monotonic() - self.start, rooms))
            self.stop.wait(2.0)

    def last(self) -> Optional[Sample]:
        with self.lock:
            return self.samples[-1] if self.samples else None

    def first(self, wanted) -> Optional[Sample]:
        with self.lock:
            return next((s for s in self.samples if wanted(s)), None)


def ax_round_trips(t: Row, app: kit.App, name: str, count: int = 20) -> List[float]:
    """Sets the composer of the open conversation `name` `count` times and times each request: the app answers an
    Accessibility request on its main thread, so the round trip is how long typing would wait for it."""
    query = f"role=AXTextArea;label=Message {name}"
    times: List[float] = []
    for n in range(count):
        started = time.monotonic()
        try:
            app.set(query, f"typing probe {n}")
        except kit.Fail:
            break
        times.append(time.monotonic() - started)
        time.sleep(0.1)
    try:
        app.set(query, "")
    except kit.Fail:
        pass
    return times


def describe(times: List[float]) -> str:
    if not times:
        return "none measured"
    ordered = sorted(times)
    p95 = ordered[min(len(ordered) - 1, int(len(ordered) * 0.95))]
    return f"median {statistics.median(ordered) * 1000:.0f} ms, p95 {p95 * 1000:.0f} ms, max {ordered[-1] * 1000:.0f} ms ({len(ordered)})"


def store_bytes(t: Row) -> Tuple[int, int]:
    """The account store's bytes and the search file's beside it, each with its write-ahead log."""
    store, search = 0, 0
    for found in t.stores():
        for suffix in ("", "-wal", "-shm"):
            path = Path(str(found) + suffix)
            if path.exists():
                store += path.stat().st_size
            path = Path(str(found.parent / "search.sqlite") + suffix)
            if path.exists():
                search += path.stat().st_size
    return store, search


def live_message(t: Row, app: kit.App, report: Any, server: kit.Server, manifest: Dict[str, Any], watch: "StoreWatch",
                 when: str, small: bool = False) -> None:
    """A plain direct conversation's partner sends a message while it is open (the largest such conversation, or with
    `small` one of 60 messages); the times until the store holds it and until the window shows it."""
    plain = [c for c in manifest["conversations"] if c["kind"] == "direct" and not c["encrypted"]]
    c = min(plain, key=lambda c: c["messages"]) if small else plain[0]
    when = f"{when}, {c['messages']}-message conversation"
    u = next(u for u in manifest["users"] if u["user_id"] == c["partner"] or manifest["users"].index(u) == c["partner"])
    partner = matrix.User(server.url, u["user_id"], u["password"], u["token"], u["device_id"])
    try:
        rows_first_run.time_open(t, app, report, c)
    except kit.Fail as missing:
        t.note(f"live message {when}: {missing}")
        return
    text = f"live probe {when} {int(time.time())}"
    stored: List[float] = []
    stop = threading.Event()
    started = time.monotonic()

    def watch_store() -> None:
        stores = t.stores()
        while stores and not stop.is_set():
            try:
                connection = sqlite3.connect(f"file:{stores[0]}?mode=ro", uri=True, timeout=2)
                try:
                    found = connection.execute("SELECT 1 FROM event WHERE CAST(raw AS TEXT) LIKE ? LIMIT 1",
                                               (f"%{text}%",)).fetchone()
                finally:
                    connection.close()
                if found:
                    stored.append(time.monotonic() - started)
                    return
            except sqlite3.Error:
                pass
            stop.wait(0.1)

    store_thread = threading.Thread(target=watch_store, daemon=True)
    store_thread.start()
    partner.send_text(c["room_id"], text)
    try:
        steps.wait_transcript_shows(t, app, c["name"], text, timeout=30)
        shown = time.monotonic() - started
        stop.set()
        store_thread.join(3)
        last = watch.last()
        t.note(f"a live message {when}: in the store {f'{stored[0]:.2f} s' if stored else 'not seen'}, shown in the "
               f"window {shown:.2f} s after it was sent (reads of the window included)"
               f"{f'; the sync had stored {last.messages} messages' if last else ''}")
    except kit.Fail as missing:
        stop.set()
        t.note(f"live message {when}: NOT shown within 30 s (in the store {f'{stored[0]:.2f} s' if stored else 'never'}): {missing}")


@row("S2", "The history sync fills every conversation after a fresh sign-in while the window stays responsive",
     unlocked=True)
def s2(t: Row) -> None:
    server, manifest = rows_first_run.first_run_server(t)
    user = rows_first_run.main_user(server, manifest)
    fetch = os.environ.get("S2_FETCH", "on")
    timeout = float(os.environ.get("S2_TIMEOUT", "1800"))
    recent_bound = float(os.environ.get("S2_RECENT_BOUND", "600"))
    since = datetime.now()
    report = rows_first_run.Report(t.folder / "suite-report.jsonl")
    app = t.launch(extra_env={"FABRIC_SUITE_HISTORY_FETCH": fetch, "FABRIC_SUITE_FRAMES": "watched",
                              "FABRIC_APP_REPORT": str(report.path)})
    steps.sign_in(t, app, server, user)
    start = time.monotonic()
    watch = StoreWatch(t, start)
    watch.thread.start()
    t.note(f"history sync {fetch}; the clock starts after the first-run pages")
    t.wait("the conversation list to show the account's conversations", lambda: rows_first_run.sidebar_parts(app.tree()), 120)
    readings: List[rows_first_run.Reading] = []
    typing_during: List[float] = []
    for c in rows_first_run.sample(manifest):
        try:
            reading = rows_first_run.time_open(t, app, report, c)
        except kit.Fail as missing:
            t.note(f"{c['index']}: {missing}")
            continue
        readings.append(reading)
        last = watch.last()
        t.note(reading.line() + (f"  [store: {last.messages} msgs, {last.recent}/{last.rooms} rooms at 200, "
                                 f"{last.complete} complete, {last.at:.0f} s]" if last else ""))
        if len(readings) % 10 == 1 and reading.shown_after is not None:
            typing_during += ax_round_trips(t, app, c["name"], 10)
        if len(readings) == 2:
            live_message(t, app, report, server, manifest, watch, "during the sync")
            live_message(t, app, report, server, manifest, watch, "during the sync", small=True)
    t.note(f"Accessibility round trips on the composer during the sync (typing stand-in): {describe(typing_during)}")
    deadline = start + timeout
    next_note = time.monotonic() + 30
    while time.monotonic() < deadline:
        last = watch.last()
        if last and last.complete >= last.rooms:
            break
        if time.monotonic() >= next_note and last:
            t.note(f"{last.at:.0f} s: {last.messages} messages stored, {last.recent}/{last.rooms} conversations at 200, "
                   f"{last.complete} complete")
            next_note += 30
        time.sleep(1)
    watch.stop.set()
    watch.thread.join(5)
    last = watch.last()
    recent = watch.first(lambda s: s.recent >= s.rooms)
    complete = watch.first(lambda s: s.complete >= s.rooms)
    if last:
        end = complete or last
        rate_window = [s for s in watch.samples if s.messages > 0 and s.at <= end.at]
        rate = ((rate_window[-1].messages - rate_window[0].messages) / max(rate_window[-1].at - rate_window[0].at, 1)
                if len(rate_window) > 1 else 0)
        size, search = store_bytes(t)
        t.note(f"every conversation at 200 messages (or all it has): "
               f"{f'{recent.at:.0f} s' if recent else 'not reached'}; everything on the device: "
               f"{f'{complete.at:.0f} s' if complete else f'not reached in {timeout:.0f} s'}; stored {last.messages} of "
               f"{manifest['messages']} messages, {rate:.0f} messages a second from the first reading to the end of the sync; account store "
               f"{size / 1e6:.1f} MB and search file {search / 1e6:.1f} MB: {(size + search) / max(last.messages, 1):.0f} "
               f"bytes a stored message ({size / max(last.messages, 1):.0f} in the store)")
    after = rows_first_run.sample(manifest)[0]
    try:
        rows_first_run.time_open(t, app, report, after)
        t.note(f"Accessibility round trips on the composer after the sync: "
               f"{describe(ax_round_trips(t, app, after['name'], 20))}")
    except kit.Fail as missing:
        t.note(f"after the sync: {missing}")
    for n in range(3):
        live_message(t, app, report, server, manifest, watch, f"after the sync ({n + 1})")
        live_message(t, app, report, server, manifest, watch, f"after the sync ({n + 1})", small=True)
    rows_i1_i3.report_frames(t, app, since)
    shown = [r.shown_after for r in readings if r.shown_after is not None]
    # The copy's own time from its navigation to the first message rows: what the sync can make slow. The open itself
    # (the list's cell, or the toolbar search's suggestion for a conversation the list does not draw) is S1's to time.
    after_navigation = [r.shown_after - r.navigated_after for r in readings
                        if r.shown_after is not None and r.navigated_after is not None]
    median = statistics.median(shown) if shown else float("inf")
    rows_median = statistics.median(after_navigation) if after_navigation else float("inf")
    t.note(f"{len(readings)} conversations opened during the sync: open to rows median {median:.2f} s, slowest "
           f"{max(shown, default=0):.2f} s; navigation to rows median {rows_median:.2f} s, slowest "
           f"{max(after_navigation, default=0):.2f} s; empty {sum(r.shown_after is None for r in readings)}, vanished "
           f"{sum(r.vanished for r in readings)}, load-missing buttons {sum(r.gap_button for r in readings)}")
    t.check(not any(r.vanished for r in readings), "no shown messages vanished while the sync ran")
    t.check(all(r.shown_after is not None for r in readings), "every conversation opened during the sync showed messages")
    t.check(rows_median <= ROWS_BOUND, f"conversations opened during the sync show their stored messages within "
            f"{ROWS_BOUND:g} s of the navigation at the median (median {rows_median:.2f} s)")
    if fetch == "on":
        t.check(recent is not None and recent.at <= recent_bound,
                f"every conversation holds 200 messages (or all it has) within {recent_bound:.0f} s of sign-in")
