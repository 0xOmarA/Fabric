"""The first-run rows (the owner's reports of 2026-11-22, section S1): a fresh sign-in on the first-run account of
`first_run_account.py` (150 conversations, 40 direct, histories up to 30,000 messages), then every sampled
conversation selected in turn and timed from the select to its first messages in the transcript.

S1 times each conversation and reads, for each, what the window did: shown within a second; shown later (how long);
shown and then gone again (fault b); still empty after the wait (fault a, then whether a second select shows it); a
"Load missing messages" button in its transcript (fault c). It prints one line per conversation and a summary; it
fails when a conversation is never shown, when shown messages vanish, or when the median time is over a second.

The times are the copy's own: the suite report (`FABRIC_APP_REPORT`) records each time the main transcript's count of
message rows goes from none to some or back (`transcriptRows`), stamped on CLOCK_UPTIME_RAW, which the row reads
just before it opens a conversation. A conversation is opened by its cell in the list when the list draws it, else
by its suggestion under the toolbar search field (the list gives Accessibility only the cells it draws).

    scripts/acceptance.sh --only S1 --instance <n>
    S1_SAMPLE=all scripts/acceptance.sh --only S1 --instance <n>     # every one of the 150, not the sample
"""

from __future__ import annotations

import json
import os
import re
import socket
import statistics
import threading
import uuid
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

import first_run_account
import kit
import matrix
import rows_h as h
import rows_i1_i3 as i13
import steps
from kit import Fail, Row, row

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
        self.intervals: List[str] = []
        self.navigated_after: Optional[float] = None
        self.while_empty = ""

    def line(self) -> str:
        c = self.c
        kind = ("DM" if c["kind"] == "direct" else "room") + (" enc" if c["encrypted"] else "")
        when = f"{self.shown_after:.2f} s" if self.shown_after is not None else "never"
        if self.navigated_after is not None:
            when += f" (navigated {self.navigated_after:.2f} s)"
        notes = []
        if self.vanished:
            notes.append("VANISHED after being shown")
        if self.gap_button:
            notes.append("load-missing button on screen")
        if self.shown_after is None:
            notes.append("EMPTY" + (f", shown {self.reselect_after:.2f} s after a second select"
                                    if self.reselect_after is not None else ", a second select did not help")
                         + f"; the window: {self.seen}")
        if self.while_empty:
            notes.append(f"while empty the transcript read {self.while_empty}")
        if self.shown_after is None:
            pass
        elif self.shown_after > SHOWN_BOUND:
            notes.append("SLOW" + (f"; longest intervals inside: {self.intervals}" if self.intervals else ""))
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


def gap_on_screen(tree: List[Dict[str, Any]]) -> bool:
    """Whether a "Load missing messages" button lies inside the visible part of the transcript (the table lays out rows
    beyond the screen too, which Accessibility also lists)."""
    table = next((n for n in tree if n["role"] == "AXTable" and steps.TRANSCRIPT in (n.get("title"), n.get("description"))), None)
    if table is None:
        return False
    area = next((n for n in tree if n["role"] == "AXScrollArea" and table["path"].startswith(n["path"] + "/")), None)
    shown = (area or table).get("frame") or []
    for n in tree:
        if GAP_BUTTON not in (n.get("title") or "") + (n.get("description") or ""):
            continue
        frame = n.get("frame") or []
        if len(frame) == 4 and len(shown) == 4 and frame[1] < shown[1] + shown[3] and frame[1] + frame[3] > shown[1]:
            return True
    return False


def longest_intervals(watch: Any, pid: int, start_us: int, end_us: int, count: int = 6) -> List[str]:
    """The `count` longest signpost intervals of `pid` that overlap [start_us, end_us] (the log's wall clock)."""
    begins: Dict[Tuple[Any, Any], Dict[str, Any]] = {}
    found: List[Tuple[float, str]] = []
    for e in watch.matching(lambda e: e.get("processID") == pid and e.get("signpostType") in ("begin", "end")):
        key = (e.get("signpostID"), e.get("signpostName"))
        if e.get("signpostType") == "begin":
            begins[key] = e
            continue
        begun = begins.pop(key, None)
        if begun is None:
            continue
        first, last = i13.log_us(begun["timestamp"]), i13.log_us(e["timestamp"])
        if last >= start_us and first <= end_us:
            found.append(((last - first) / 1000, f"{e.get('signpostName')} {(last - first) / 1000:.0f} ms "
                                                 f"(thread {begun.get('threadID')})"))
    return [text for _, text in sorted(found, reverse=True)[:count]]


class SlowServer:
    """A TCP proxy in front of the row's tuwunel that makes it as slow as a large company server: the first sync's room
    snapshot (every `/sync` without `since` after the first, which is the skeleton) takes `snapshot` seconds to compute
    from the first such request, as a server that keeps computing after a client gave up: a request is held until then,
    one after it passes at once (a negative `snapshot` never answers); every `/messages` is held `messages` seconds. Each connection's requests are passed on in
    order, so holding one holds the requests behind it on that connection only, as a busy server does."""

    def __init__(self, port: int, upstream: int, snapshot: float, messages: float):
        self.url = f"http://127.0.0.1:{port}"
        self.upstream, self.snapshot, self.messages = upstream, snapshot, messages
        self.lock = threading.Lock()
        self.skeleton_seen = False
        self.snapshot_asked: Optional[float] = None
        self.held: List[Tuple[str, float]] = []
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(("127.0.0.1", port))
        self.sock.listen(128)
        self.sock.settimeout(0.2)
        self.running = True
        self.open: List[socket.socket] = []
        threading.Thread(target=self._accept, daemon=True).start()

    def _accept(self) -> None:
        while self.running:
            try:
                client, _ = self.sock.accept()
            except OSError:
                continue
            try:
                server = socket.create_connection(("127.0.0.1", self.upstream), timeout=10)
                server.settimeout(None)
            except OSError:
                client.close()
                continue
            self.open += [client, server]
            threading.Thread(target=self._requests, args=(client, server), daemon=True).start()
            threading.Thread(target=i13.CountingProxy._pipe, args=(server, client), daemon=True).start()

    def delay(self, head: str) -> float:
        target = head.split(" ", 2)[1] if head.count(" ") >= 2 else ""
        path, _, query = target.partition("?")
        if path.endswith("/sync") and "since=" not in query:
            with self.lock:
                first = not self.skeleton_seen
                self.skeleton_seen = True
            if first:
                return 0.0
            if self.snapshot < 0:
                return 10.0 ** 7
            with self.lock:
                if self.snapshot_asked is None:
                    self.snapshot_asked = time.monotonic()
                ready = self.snapshot_asked + self.snapshot
            return max(0.0, ready - time.monotonic())
        if path.endswith("/messages"):
            return self.messages
        return 0.0

    def _requests(self, client: socket.socket, server: socket.socket) -> None:
        """Passes the client's requests on one at a time, each after its delay (HTTP/1.1: a head, then Content-Length
        bytes)."""
        pending = b""
        try:
            while True:
                end = pending.find(b"\r\n\r\n")
                while end < 0:
                    data = client.recv(65536)
                    if not data:
                        return
                    pending += data
                    end = pending.find(b"\r\n\r\n")
                head = pending[:end].decode("latin-1")
                match = re.search(r"(?im)^content-length:\s*(\d+)", head)
                total = end + 4 + (int(match.group(1)) if match else 0)
                while len(pending) < total:
                    data = client.recv(65536)
                    if not data:
                        return
                    pending += data
                wait = self.delay(head)
                if wait > 0:
                    with self.lock:
                        self.held.append((head.split(" ", 2)[1].split("?", 1)[0], wait))
                    time.sleep(wait)
                server.sendall(pending[:total])
                pending = pending[total:]
        except OSError:
            pass
        finally:
            for s in (client, server):
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

    def close(self) -> None:
        self.running = False
        for s in self.open:
            try:
                s.close()
            except OSError:
                pass
        self.sock.close()


def react_last(server: kit.Server, manifest: Dict[str, Any], conversations: List[Dict[str, Any]]) -> None:
    """Makes a reaction the newest event of each of `conversations` (plain ones): their partner or a member reacts to
    the conversation's last message, as people do, so the first sync's one newest event draws no row of its own."""
    users = {u["user_id"]: u for u in manifest["users"]}
    for c in conversations:
        sender = users[c["partner"]] if c["partner"] else users[manifest["users"][1]["user_id"]]
        matrix.request(server.url, "PUT", f"/_matrix/client/v3/rooms/{matrix.quote(c['room_id'])}/send/m.reaction/"
                       f"{uuid.uuid4().hex}", sender["token"],
                       {"m.relates_to": {"rel_type": "m.annotation", "event_id": c["last_event"], "key": "👍"}})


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

    def navigated(self, room: str, since: int) -> Optional[int]:
        """The stamp of the first navigation to `room` at or after `since`."""
        return next((int(line["uptimeNanoseconds"]) for line in self.lines()
                     if line.get("event") == "navigated" and (line.get("destination") or {}).get("room") == room
                     and "uptimeNanoseconds" in line and int(line["uptimeNanoseconds"]) >= since), None)

    def rows(self, room: str, since: int) -> List[Tuple[int, int]]:
        return [(int(line["uptimeNanoseconds"]), int(line["messages"])) for line in self.lines()
                if line.get("event") == "transcriptRows" and line.get("room") == room
                and int(line["uptimeNanoseconds"]) >= since]


def time_open(t: Row, app: kit.App, report: Report, c: Dict[str, Any], watch: Any = None) -> Reading:
    """Opens `c` and reads the copy's report until its transcript shows message rows (or `EMPTY_BOUND` passes), then
    watches `STAY_WATCH` seconds for them to go again. The time is the copy's own, from just before the open to the
    report's line; one read of the window afterwards checks the header and looks for a load-missing button."""
    reading = Reading(c)
    name, room = c["name"], c["room_id"]
    reading.way, act = opener(t, app, name)
    started = uptime_ns()
    started_wall = time.time()
    act()
    deadline = time.monotonic() + EMPTY_BOUND
    while time.monotonic() < deadline:
        shown = [(stamp, count) for stamp, count in report.rows(room, started) if count > 0]
        reading.reads += 1
        navigated = report.navigated(room, started)
        if not shown and not reading.while_empty and navigated is not None and uptime_ns() - navigated > 400_000_000:
            # What the person sees while the conversation shows no message yet (0.4 s after it opened).
            seen = steps.conversation(app)
            reading.while_empty = (f"{seen.texts[-4:]}" if seen.is_of(name) else f"not open yet: {seen.describe()}")[:300]
            continue
        if shown:
            reading.shown_after = (shown[0][0] - started) / 1e9
            reading.count = shown[0][1]
            navigated = report.navigated(room, started)
            reading.navigated_after = (navigated - started) / 1e9 if navigated is not None else None
            break
        time.sleep(0.05)
    if reading.shown_after is not None:
        time.sleep(STAY_WATCH)
        lines = report.rows(room, started)
        first = next(i for i, (_, count) in enumerate(lines) if count > 0)
        reading.vanished = any(count == 0 for _, count in lines[first + 1:])
        tree = app.tree()
        seen = steps.conversation_in(tree)
        reading.gap_button = gap_on_screen(tree)
        if watch is not None and reading.shown_after > SHOWN_BOUND:
            start_us = int(started_wall * 1e6)
            reading.intervals = longest_intervals(watch, app.pid, start_us, start_us + int(reading.shown_after * 1e6))
        if not seen.is_of(name):
            reading.seen = f"another conversation is open: {seen.describe()}"
        return reading
    tree = app.tree()
    seen = steps.conversation_in(tree)
    reading.gap_button = gap_on_screen(tree)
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


# The newest messages of each joined conversation that the store holds without a gap among them, counted from outside
# the copy (read-only beside it): a conversation holds "a screen" with at least `SCREEN` of them.
SCREEN = 20
SCREENS_SQL = f"""
SELECT COUNT(*) FROM (
  SELECT (SELECT COUNT(*) FROM timeline_item AS i WHERE i.sequence_id = s.sequence_id AND i.kind = 1
          AND i.order_key > COALESCE((SELECT MAX(g.order_key) FROM timeline_item AS g
                                      WHERE g.sequence_id = s.sequence_id AND g.kind = 2), x'')) AS newest
  FROM timeline_sequence AS s JOIN room_meta AS m ON m.room_nid = s.room_nid
  WHERE s.role = 1 AND m.own_membership = 1)
WHERE newest >= {SCREEN}
"""
PENDING_SQL = "SELECT COUNT(*) FROM bootstrap_plan WHERE state != 3"
# What else the first sync's snapshot brings: a room's full state, the account's own read positions, exact unread counts;
# and the member lists, which the history sync also loads.
FULL_STATE_SQL = "SELECT COUNT(*) FROM room_meta WHERE own_membership = 1 AND state_coverage = 2"
MEMBERS_SQL = "SELECT COUNT(*) FROM room_meta WHERE own_membership = 1 AND member_coverage = 2"
OWN_READ_SQL = ("SELECT COUNT(DISTINCT r.room_nid) FROM receipt AS r JOIN user_ref AS u ON u.user_nid = r.user_nid "
                "WHERE u.user_id = '@main:localhost'")
EXACT_UNREAD_SQL = "SELECT COUNT(*) FROM room_unread WHERE thread = 1 AND certainty = 0"
# The conversations S1_FIRSTSYNC opens, and when (seconds after the first-run pages): none of them opened before.
FIRST_SYNC_OPENS = ((10, 45), (60, 77), (300, 121))


def first_sync(t: Row, app: kit.App, report: Report, manifest: Dict[str, Any], slow: Optional["SlowServer"],
               signed_in: float, until: float) -> None:
    """S1_FIRSTSYNC=<seconds>: watches the first sync from outside for at most `until` seconds. Every 5 s: how many of
    the conversations hold a screen of their newest messages, and how many rooms' first-sync snapshots are still
    pending; at 10 s, 60 s and 300 s a conversation not opened before is opened and what it shows is noted. Notes the
    second at which every conversation held a screen, and the second at which no snapshot was pending."""
    total = len(manifest["conversations"])
    marks: Dict[str, float] = {}
    opens = list(FIRST_SYNC_OPENS)
    last_line = 0.0
    while True:
        now = time.monotonic() - signed_in
        full = i13.store_read(t, SCREENS_SQL) or 0
        pending = i13.store_read(t, PENDING_SQL)
        if full >= total and "all" not in marks:
            marks["all"] = now
        if pending == 0 and "snapshots" not in marks:
            marks["snapshots"] = now
        if now - last_line >= 30:
            last_line = now
            held = len(slow.held) if slow else 0
            line = (f"{now:5.0f} s: {full} of {total} conversations hold a screen of their newest messages; "
                    f"snapshots pending: {pending}; full state: {i13.store_read(t, FULL_STATE_SQL)}; full member lists: "
                    f"{i13.store_read(t, MEMBERS_SQL)}; own read positions: {i13.store_read(t, OWN_READ_SQL)}; exact "
                    f"unread counts: {i13.store_read(t, EXACT_UNREAD_SQL)}; requests the slow server held: {held}")
            t.note(line)
            print(f"    S1 {line}", flush=True)
        if opens and now >= opens[0][0]:
            at, index = opens.pop(0)
            c = manifest["conversations"][index]
            started = uptime_ns()
            try:
                way, act = opener(t, app, c["name"])
            except Fail as missing:
                # Search may not offer it yet under a busy sync: the next drawn cell instead, or try again in 5 s.
                drawn = [n for n in drawn_cells(app) if n != c["name"]]
                if not drawn:
                    opens.insert(0, (at + 5, index))
                    t.note(f"{c['name']} not reachable at {now:.0f} s: {missing}")
                    continue
                c = next((x for x in manifest["conversations"] if x["name"] == drawn[-1]), c)
                way, act = "list", (lambda name=c["name"]: app.select(f"role=AXCell;label={name}"))
            act()
            time.sleep(2)
            shown = report.rows(c["room_id"], started)
            seen = steps.conversation(app)
            line = (f"opened {c['name']} ({c['messages']} messages) at {now:.0f} s by {way}: "
                    + (f"{shown[0][1]} message rows {(shown[0][0] - started) / 1e9:.2f} s after the open"
                       if shown and shown[0][1] > 0 else "no message rows within 2 s")
                    + f"; the transcript's last texts: {[x[:50] for x in seen.texts[-3:]]}")
            t.note(line)
            print(f"    S1 {line}", flush=True)
        if ("all" in marks and not opens and "snapshots" in marks) or now > until:
            break
        time.sleep(5)
    t.note(f"first sync: every conversation held a screen of its newest messages at "
           f"{marks['all']:.0f} s" if "all" in marks else f"first sync: not every conversation held a screen after {until:g} s")
    t.note(f"first sync: no room snapshot pending from {marks['snapshots']:.0f} s" if "snapshots" in marks
           else f"first sync: room snapshots still pending after {time.monotonic() - signed_in:.0f} s "
                f"({i13.store_read(t, PENDING_SQL)})")
    t.check("all" in marks, f"every one of the {total} conversations held a screen of its newest messages within "
            f"{until:g} s of sign-in")


def drawn_cells(app: kit.App) -> List[str]:
    """The names of the account's conversations whose cells the list draws now, in list order."""
    names = []
    for n in app.tree():
        label = (n.get("title") or n.get("description") or "")
        if n["role"] == "AXCell" and label.startswith(first_run_account.PREFIX + " "):
            names.append(label.split(",")[0].strip())
    return names


def click_around(t: Row, app: kit.App, report: Report, manifest: Dict[str, Any], signed_in: float, seconds: float,
                 watch: Any = None) -> None:
    """S1_CLICKS=<seconds>: from the end of the first-run pages, with the history sync writing, selects a conversation the
    list draws every two seconds (the next drawn one after the last, round the list) for `seconds`. For each open, from the
    copy's report: milliseconds from the navigation to the first message rows, and whether the pane, once the switch
    picture lifted, drew neither rows nor its loading state (blank). Fails on a blank pane or a median over 200 ms."""
    rooms = {c["name"]: c["room_id"] for c in manifest["conversations"]}
    opened: List[Tuple[str, float, Optional[float], bool, float]] = []
    last = ""
    visited: set = set()
    while time.monotonic() - signed_in < seconds:
        tick = time.monotonic()
        names = [n for n in drawn_cells(app) if n in rooms and n != last]
        fresh = [n for n in names if n not in visited]
        if names and not fresh:
            visited.clear()
            fresh = names
        if fresh:
            name = fresh[0]
            last = name
            visited.add(name)
            room = rooms[name]
            started = uptime_ns()
            started_wall = time.time()
            app.select(f"role=AXCell;label={name}")
            deadline = time.monotonic() + 1.8
            shown_ms: Optional[float] = None
            navigated: Optional[int] = None
            while time.monotonic() < deadline:
                navigated = navigated or report.navigated(room, started)
                rows = [stamp for stamp, count in report.rows(room, started) if count > 0]
                if navigated and rows:
                    shown_ms = (rows[0] - navigated) / 1e6
                    break
                time.sleep(0.05)
            panes = [line for line in report.lines() if line.get("event") == "paneShown" and line.get("room") == room
                     and int(line["uptimeNanoseconds"]) >= started]
            blank = any(int(line["rows"]) == 0 and not line["loading"] for line in panes)
            opened.append((name, time.monotonic() - signed_in, shown_ms, blank, (navigated - started) / 1e6 if navigated else -1))
            line = (f"{opened[-1][1]:5.0f} s {name}: " + (f"rows {shown_ms:.0f} ms after the navigation" if shown_ms is not None
                                                          else "no message rows within 1.8 s")
                    + ("; BLANK pane" if blank else ""))
            if watch is not None and shown_ms is not None and shown_ms > 200 and navigated:
                start_us = int((started_wall + (navigated - started) / 1e9) * 1e6)
                line += f"; longest intervals inside: {longest_intervals(watch, app.pid, start_us, start_us + int(shown_ms * 1000))}"
            print(f"    S1 {line}", flush=True)
            t.note(line)
        time.sleep(max(0.0, 2.0 - (time.monotonic() - tick)))
    times = sorted(ms for _, _, ms, _, _ in opened if ms is not None)
    blanks = [name for name, _, _, blank, _ in opened if blank]
    missing = [name for name, _, ms, _, _ in opened if ms is None]
    median = statistics.median(times) if times else float("inf")
    t.note(f"{len(opened)} opens: navigation to first rows median {median:.0f} ms, p90 "
           f"{times[int(len(times) * 0.9)] if times else 0:.0f} ms, slowest {max(times, default=0):.0f} ms; over 200 ms: "
           f"{sum(1 for v in times if v > 200)}; no rows within 1.8 s: {len(missing)}; blank panes: {len(blanks)} {blanks[:10]}")
    gone = [line for line in report.lines() if line.get("event") == "transcriptRows" and int(line["messages"]) == 0]
    t.note(f"message rows that vanished inside an open conversation: {len(gone)}")
    t.check(not blanks, f"no pane was shown blank ({len(blanks)} were)")
    t.check(not gone, f"no message rows vanished ({len(gone)} did)")
    t.check(median <= 200, f"a conversation opens to its rows in a median of at most 200 ms (median {median:.0f} ms)")


@row("S1", "Conversations open with their messages at once after a fresh sign-in on a large account", unlocked=True)
def s1(t: Row) -> None:
    server, manifest = first_run_server(t)
    user = main_user(server, manifest)
    # S1_SLOW="<snapshot seconds>,<messages seconds>": the server as slow as a large company server (`SlowServer`), and
    # a reaction as the newest event of every plain direct conversation.
    slow: Optional[SlowServer] = None
    if os.environ.get("S1_SLOW"):
        snapshot, messages = (float(v) for v in os.environ["S1_SLOW"].split(","))
        react_last(server, manifest, [c for c in manifest["conversations"] if c["kind"] == "direct" and not c["encrypted"]])
        slow = SlowServer(t.instance.port_base + 5, server.port, snapshot, messages)
        t.note(f"slow server: first-sync room snapshots held {snapshot:g} s, history pages {messages:g} s; a reaction is "
               f"the newest event of every plain direct conversation")
    report = Report(t.folder / "suite-report.jsonl")
    # S1_SIGNPOSTS=1: the copy's signposts on, and the longest intervals inside each slow open printed with it.
    watch = i13.SignpostWatch() if os.environ.get("S1_SIGNPOSTS") == "1" else None
    # The history sync runs, as in the shipped app (a test copy leaves it off unless told); S1_HISTORY=off turns it off.
    extra = {"FABRIC_APP_REPORT": str(report.path), "FABRIC_SUITE_HISTORY_FETCH": os.environ.get("S1_HISTORY", "on")}
    if watch is not None:
        extra["FABRIC_SIGNPOSTS"] = "on"
    app = t.launch(extra_env=extra)
    steps.sign_in(t, app, type("Through", (), {"url": slow.url})() if slow else server, user)
    signed_in = time.monotonic()
    chosen = sample(manifest)
    t.wait("the conversation list to show the account's conversations", lambda: sidebar_parts(app.tree()), 120)
    t.note(f"the list shows the account's conversations {time.monotonic() - signed_in:.1f} s after the first-run pages")
    if os.environ.get("S1_CLICKS"):
        click_around(t, app, report, manifest, signed_in, float(os.environ["S1_CLICKS"]), watch)
        return
    if os.environ.get("S1_FIRSTSYNC"):
        try:
            first_sync(t, app, report, manifest, slow, signed_in, float(os.environ["S1_FIRSTSYNC"]))
        finally:
            if slow is not None:
                slow.close()
        return
    readings: List[Reading] = []
    for c in chosen:
        try:
            reading = time_open(t, app, report, c, watch)
        except Fail as missing:
            t.note(f"{c['index']}: {missing}")
            continue
        readings.append(reading)
        t.note(reading.line())
        print(f"    S1 {reading.line()}", flush=True)
    if watch is not None:
        watch.stop()
    if slow is not None:
        t.note(f"slow server held {len(slow.held)} requests: {sum(1 for p, _ in slow.held if p.endswith('/sync'))} "
               f"snapshots, {sum(1 for p, _ in slow.held if p.endswith('/messages'))} history pages")
        slow.close()
    gone = [line for line in report.lines() if line.get("event") == "transcriptRows" and int(line["messages"]) == 0]
    titles = {c["room_id"]: c["index"] for c in manifest["conversations"]}
    t.note(f"message rows that vanished inside an open conversation over the whole run (the copy's report): "
           f"{[titles.get(line['room'], line['room']) for line in gone] or 'none'}")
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
    t.check(not vanished and not gone, f"no conversation's shown messages vanished (vanished while watched: "
            f"{[r.c['index'] for r in vanished]}, over the run: {len(gone)})")
    t.check(median <= SHOWN_BOUND, f"the median conversation shows its messages within {SHOWN_BOUND:g} s "
            f"(median {median:.2f} s)")
