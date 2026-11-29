"""I. Performance: the send echo (I4) and the idle wakeups of the app and the agent (I5).

The budgets are those of docs/architecture/00-backbone.md 9.1 ("this table is the single source"), under
docs/REQUIREMENTS.md's "Super performant" and "The agent must be light: small memory footprint, near-zero CPU while
idle, long-polling rather than busy loops". REQUIREMENTS.md also says wall-clock and CPU figures never gate a test; a
row here is no unit test, it is the owner's check of the real bundle, so it compares its figures with the budgets and
says which held. Figures taken on a loaded Mac are not evidence either way: run these rows on a quiet machine.

Both rows put a small HTTP proxy of their own (`HoldingProxy`) between the app and the row's tuwunel: the app signs in
to the proxy's address, so every request of the app and of its agent passes it and is counted, and I4 holds the
send's answer back.
"""

from __future__ import annotations

import ctypes
import http.client
import json
import math
import os
import re
import secrets
import ssl
import subprocess
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional, Tuple

import kit
import steps
from kit import Fail, Row, row

# MARK: Budgets (docs/architecture/00-backbone.md 9.1; docs/architecture/40-edge-and-surface.md ES-B11, ES-B12, N7)

ECHO_BUDGET_MS = 16.0          # "Submit to echo visible: p95 16 ms, independent of disk load"
AGENT_CPU_BUDGET = 0.1         # "Agent idle work ... CPU over 10 minutes against 0.1%"
APP_CPU_BUDGET_SHOWN = 2.0     # ES-B11: "window frontmost and static / occluded / minimised: under 2% / 0.5% / 0.5%"
APP_CPU_BUDGET_HIDDEN = 0.5
POLL_PERIOD = 30.0             # ES-B12: "exactly one long poll per 30 s period ... nothing else; non-owner: none"
QUIET_SECONDS = 20.0           # the window starts after this long with nothing but long polls, and this long after a take-over
LIST_REST_SECONDS = 65.0       # the window opens this long after a sync answer whose device_lists.changed named anyone:
                               # the app reads those keys with its first sync batch past the 60 s it rests a list it
                               # read (DeviceTracker restAfterAnswer, the owner's report of 11-17), a key query owed
# N7 "No sub-minute timers; one long poll per owner". The budget names no wakeup rate, so these two are this row's
# reading of it: a process whose only timers are a 30 s long poll, a 5-minute safety pass and a token refresh wakes a
# handful of times a minute, plus what the system sends a Cocoa app. Above these rates something wakes it on a short
# period; above BUSY_WAKEUPS it is a busy loop (a timer with a zero interval fires thousands of times a second).
AGENT_WAKEUPS_BUDGET = 1.0     # per second
APP_WAKEUPS_BUDGET = 2.0       # per second
BUSY_WAKEUPS = 50.0            # per second
BUSY_CPU = 5.0                 # percent
# N7 "No sub-minute timers": a token refresh is a request the server demands (Synapse's refreshable access tokens last
# 5 minutes by default; the tokens of this runner's tuwunel outlast the window), so an idle process may refresh, but
# never twice within this many seconds, which would be a loop.
REFRESH_SPACING = 60.0
REFRESH = re.compile(r"/_matrix/client/(?:v3|r0)/refresh$")
ID_IN_PATH = re.compile(r"![^/]+|@[^/]+|\$[^/]+|/send/[^/]+/[^/]+$")


# MARK: The proxy


class Exchange:
    """One request through the proxy: what it was (method and path, never headers, query or body) and when."""

    def __init__(self, method: str, path: str):
        self.method = method
        self.path = path
        self.arrived = time.monotonic()
        self.forwarded: Optional[float] = None
        self.answered: Optional[float] = None
        self.status: Optional[int] = None
        self.held = False
        self.lists_changed = False    # a sync answer whose device_lists.changed named anyone (a key query owed)

    @property
    def is_sync(self) -> bool:
        return self.path.endswith("/sync")


class Hold:
    def __init__(self, pattern: str, stage: str):
        self.pattern = re.compile(pattern)
        self.stage = stage            # "request": not forwarded until released; "answer": forwarded, answer kept back
        self.released = threading.Event()
        self.exchange: Optional[Exchange] = None


class HoldingProxy:
    """A plain HTTP/1.1 relay to `upstream` on 127.0.0.1:`port`. It records every exchange, can hold the first request
    matching a pattern (before forwarding it, or after, keeping its answer back) until `release`, and notes when an
    answer carried a given string (a sync that delivered an event). It keeps no header and logs nothing."""

    HOP = {"connection", "keep-alive", "proxy-connection", "transfer-encoding", "te", "trailer", "upgrade", "host",
           "content-length"}

    def __init__(self, upstream: str, port: int, *, tls: Optional[ssl.SSLContext] = None):
        parsed = urllib.parse.urlparse(upstream)
        self.upstream = (parsed.hostname or "127.0.0.1", parsed.port or 80)
        scheme = "https" if tls else "http"
        self.url = f"{scheme}://127.0.0.1:{port}"
        self.lock = threading.Lock()
        self.exchanges: List[Exchange] = []
        self.holds: List[Hold] = []
        self.needles: Dict[bytes, Optional[float]] = {}
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                pass

            def do_GET(self) -> None:
                proxy.relay(self)

            do_PUT = do_POST = do_DELETE = do_OPTIONS = do_HEAD = do_PATCH = do_GET

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                pass  # a client that drops its connection (a cancelled long poll) is no failure of the row

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        if tls is not None:
            self.server.socket = tls.wrap_socket(self.server.socket, server_side=True)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    # Control

    def hold(self, pattern: str, stage: str) -> Hold:
        hold = Hold(pattern, stage)
        with self.lock:
            self.holds.append(hold)
        return hold

    def watch(self, needle: str) -> None:
        with self.lock:
            self.needles[needle.encode()] = None

    def delivered(self, needle: str) -> Optional[float]:
        with self.lock:
            return self.needles.get(needle.encode())

    def since(self, start: float, end: Optional[float] = None) -> List[Exchange]:
        with self.lock:
            return [e for e in self.exchanges if e.arrived >= start and (end is None or e.arrived <= end)]

    def in_flight(self) -> List[Exchange]:
        with self.lock:
            return [e for e in self.exchanges if e.answered is None]

    def lists_changed_at(self) -> Optional[float]:
        """When the last sync answer whose device_lists.changed named anyone was answered; None before any."""
        with self.lock:
            return max((e.answered for e in self.exchanges if e.lists_changed and e.answered is not None), default=None)

    def stop(self) -> None:
        with self.lock:
            for hold in self.holds:
                hold.released.set()
        self.server.shutdown()
        self.server.server_close()

    # Relay

    def relay(self, handler: BaseHTTPRequestHandler) -> None:
        exchange = Exchange(handler.command, urllib.parse.urlsplit(handler.path).path)
        with self.lock:
            self.exchanges.append(exchange)
            hold = next((h for h in self.holds if h.exchange is None and h.pattern.search(exchange.path)), None)
            if hold:
                hold.exchange = exchange
                exchange.held = True
        body = self.read_body(handler)
        if hold and hold.stage == "request":
            hold.released.wait(300)
        headers = {k: v for k, v in handler.headers.items() if k.lower() not in self.HOP}
        connection = http.client.HTTPConnection(*self.upstream, timeout=600)
        try:
            exchange.forwarded = time.monotonic()
            connection.request(handler.command, handler.path, body=body, headers=headers)
            response = connection.getresponse()
            payload = response.read()
            status, reason, answer_headers = response.status, response.reason, response.getheaders()
        except OSError:
            status, reason, answer_headers, payload = 502, "Bad Gateway", [], b""
        finally:
            connection.close()
        if hold and hold.stage == "answer":
            hold.released.wait(300)
        with self.lock:
            for needle, seen in self.needles.items():
                if seen is None and needle in payload:
                    self.needles[needle] = time.monotonic()
        exchange.lists_changed = exchange.is_sync and status == 200 and names_changed_lists(payload)
        try:
            handler.send_response(status, reason)
            for key, value in answer_headers:
                if key.lower() not in self.HOP:
                    handler.send_header(key, value)
            handler.send_header("Content-Length", str(len(payload)))
            handler.end_headers()
            if handler.command != "HEAD":
                handler.wfile.write(payload)
            handler.wfile.flush()
        except OSError:
            handler.close_connection = True
        exchange.status = status
        exchange.answered = time.monotonic()

    @staticmethod
    def read_body(handler: BaseHTTPRequestHandler) -> Optional[bytes]:
        length = handler.headers.get("Content-Length")
        if length is not None:
            return handler.rfile.read(int(length))
        if handler.headers.get("Transfer-Encoding", "").lower() == "chunked":
            parts = []
            while True:
                size = int(handler.rfile.readline().split(b";")[0].strip() or b"0", 16)
                if size == 0:
                    handler.rfile.readline()
                    break
                parts.append(handler.rfile.read(size))
                handler.rfile.readline()
            return b"".join(parts)
        return None


def names_changed_lists(payload: bytes) -> bool:
    """Whether a sync answer's body names anyone in device_lists.changed (an unreadable body names no one)."""
    try:
        answer = json.loads(payload)
    except ValueError:
        return False
    lists = answer.get("device_lists") if isinstance(answer, dict) else None
    return bool(isinstance(lists, dict) and lists.get("changed"))


def proxy_for(t: Row, server: Any) -> HoldingProxy:
    """The row's proxy, on the last port of the instance's block (the servers take the first ones)."""
    return HoldingProxy(server.url, t.instance.port_base + 9)


# MARK: I4


BIDI_MARKS = dict.fromkeys(map(ord, "\u200e\u200f\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069"))


def plain(text: str) -> str:
    """`text` without the invisible direction marks the app wraps names and numbers in (U+2068 ... U+2069)."""
    return text.translate(BIDI_MARKS)


def label_of(node: Dict[str, Any]) -> str:
    return plain(" ".join(node.get(k, "") or "" for k in ("title", "description", "value")))


def echo_rows(app: Any, text: str) -> List[Dict[str, Any]]:
    """The conversation's rows that carry `text`: timeline messages are `AXCell`s inside the table labelled
    "Messages", each labelled with the sender, the time, the text and the send state (TimelineRowDescription). The
    room list ("Rooms") shows a preview of the same text in its own cells, and the composer holds it before Send, so
    only cells under the Messages table count; while no such table is drawn there are none."""
    tree = app.tree()
    tables = [n["path"] for n in tree if plain(n.get("description", "") or n.get("title", "")) == "Messages"
              and n["role"] in ("AXTable", "AXOutline", "AXList", "AXScrollArea", "AXGroup")]
    return [n for n in tree if n["role"] == "AXCell" and text in label_of(n)
            and any(n["path"].startswith(path + "/") for path in tables)]


def shows(app: Any, text: str) -> bool:
    """Whether any node of the window carries `text`, direction marks ignored."""
    return any(text in label_of(n) for n in app.tree())


class Sampler:
    """Reads the window's rows of one message again and again and keeps every reading with its time."""

    def __init__(self, app: Any, text: str):
        self.app = app
        self.text = text
        self.readings: List[Tuple[float, float, List[str]]] = []

    def read(self) -> List[str]:
        start = time.monotonic()
        labels = [label_of(n) for n in echo_rows(self.app, self.text)]
        self.readings.append((start, time.monotonic(), labels))
        return labels

    def flicker(self, after: float) -> List[str]:
        """The readings since `after` that did not show exactly one row: a gap (the message gone for a moment) or a
        duplicate."""
        return [f"{len(labels)} rows at +{start - after:.2f} s" for start, _, labels in self.readings
                if start >= after and len(labels) != 1]


def send(t: Row, app: Any, text: str) -> float:
    app.set("role=AXTextArea;label=Message", text)
    pressed = time.monotonic()
    app.press("role=AXButton;exact=Send")
    return pressed


def echo_while_held(t: Row, app: Any, proxy: HoldingProxy, hold: Hold, text: str, pressed: float) -> Sampler:
    """Waits for the message's row while its send is held and checks the server's answer had not come; reports the
    time from pressing Send to the first reading that showed it."""
    sampler = Sampler(app, text)
    try:
        t.wait(f"the echo of “{text}” in the conversation", lambda: sampler.read(), 30, interval=0)
    except Fail as failure:
        tree = app.tree()
        carrying = [f"{n['role']}/{n.get('subrole', '')} at {n['path']}" for n in tree if text in label_of(n)]
        groups = [label_of(n).strip()[:90] for n in tree if n["role"] == "AXCell" and label_of(n).strip()][-6:]
        # Tell an echo that waits for the network from a message the window never exposes: answer the send and see
        # whether the message appears then.
        hold.released.set()
        try:
            t.wait("the message to appear once the send was answered", lambda: shows(app, text), 30)
            after = "it appeared only after the send was answered: the echo waits for the network"
        except Fail:
            after = "it did not appear after the answer either: the window does not expose the message at all"
        raise Fail(f"{failure}; the send {'had reached the proxy' if hold.exchange else 'had not reached the proxy'} "
                   f"after {sampler.readings and len(sampler.readings)} readings; nodes carrying the text: "
                   f"{carrying or 'none'}; the window's last labelled cells: {groups or 'none'}; {after}") from None
    start, end, _ = sampler.readings[-1]
    answered = hold.exchange is not None and hold.exchange.answered is not None
    t.check(not answered, f"the echo stood in the conversation while the server's answer to the send was held "
                          f"({'the send had reached the proxy' if hold.exchange else 'the send had not even reached the proxy yet'})")
    upper = (end - pressed) * 1000
    resolution = (end - start) * 1000
    verdict = "within" if upper <= ECHO_BUDGET_MS else "OVER"
    t.note(f"press Send to echo: at most {upper:.0f} ms, {verdict} the budget of {ECHO_BUDGET_MS:g} ms p95 (reported, "
           f"never the result: an outside upper bound, and one reading of the window takes {resolution:.0f} ms; it "
           f"shows the echo did not wait for the network)")
    return sampler


@row("I4", "Send echo", unlocked=True)
def i4(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    proxy = proxy_for(t, server)
    try:
        app = t.launch(agent=False)
        steps.sign_in(t, app, proxy, alice)
        steps.open_room(t, app, alice, bob, f"Echo room {secrets.token_hex(2)}")
        t.check(any(e.is_sync for e in proxy.exchanges), "the app syncs through the row's proxy")

        # 1. The send is held before it reaches the server: no answer, and no sync can carry the event.
        text = f"echo held {secrets.token_hex(4)}"
        hold = proxy.hold(r"/send/m\.room\.message/", "request")
        pressed = send(t, app, text)
        sampler = echo_while_held(t, app, proxy, hold, text, pressed)
        t.wait("the send to reach the proxy", lambda: hold.exchange, 30)
        t.check(not [m for m in bob.texts(t.room) if m["body"] == text],
                "the server does not have the message while the proxy holds the send")
        labels = t.wait("the held message's row to say it is sending (its label after 2 s on its way)",
                        lambda: [label for label in sampler.read() if "sending" in label], 20, interval=0)
        t.note(f"while held, the row's label ends “…, {labels[0].rsplit(', ', 1)[-1]}”")
        released = time.monotonic()
        hold.released.set()
        t.wait("the server to hold the message", lambda: [m for m in bob.texts(t.room) if m["body"] == text], 30)
        t.wait("the app to have the server's answer", lambda: hold.exchange.answered, 30)
        t.wait("the row to lose its sending state", lambda: (lambda l: len(l) == 1 and "sending" not in l[0])(sampler.read()),
               30, interval=0)
        settled = time.monotonic()
        while len([r for r in sampler.readings if r[0] > settled]) < 20:
            sampler.read()
        gaps = sampler.flicker(released)
        t.check(not gaps, f"from the release of the send to 20 readings after it settled ({len(sampler.readings)} readings "
                          f"in all), every reading showed exactly one row of the message"
                + (f"; it did not: {', '.join(gaps[:8])}" if gaps else ""))

        # 2. The send reaches the server but its answer is held, so the sync delivers the event first: the classic
        # duplicate. The echo and the synced event must stay one row.
        text = f"echo raced {secrets.token_hex(4)}"
        proxy.watch(text)
        hold = proxy.hold(r"/send/m\.room\.message/", "answer")
        pressed = send(t, app, text)
        sampler = echo_while_held(t, app, proxy, hold, text, pressed)
        t.wait("the server to hold the message", lambda: [m for m in bob.texts(t.room) if m["body"] == text], 30)
        t.wait("a sync answer to deliver the message to the app before the send's answer",
               lambda: proxy.delivered(text), 60)
        synced = proxy.delivered(text)
        while len([r for r in sampler.readings if r[0] > synced]) < 20:
            sampler.read()
        released = time.monotonic()
        hold.released.set()
        t.wait("the app to have the send's answer", lambda: hold.exchange.answered, 30)
        t.wait("the row to lose its sending state", lambda: (lambda l: len(l) == 1 and "sending" not in l[0])(sampler.read()),
               30, interval=0)
        settled = time.monotonic()
        while len([r for r in sampler.readings if r[0] > settled]) < 20:
            sampler.read()
        gaps = sampler.flicker(synced)
        t.check(not gaps, f"with the event synced {released - synced:.1f} s before the send's answer, every reading from "
                          f"the sync to 20 readings after the answer showed exactly one row of the message"
                + (f"; it did not: {', '.join(gaps[:8])}" if gaps else ""))
        copies = {b: len([m for m in bob.texts(t.room) if m["body"] == b]) for b in
                  {m["body"] for m in bob.texts(t.room) if m["body"].startswith("echo ")}}
        t.check(sorted(copies.values()) == [1, 1], f"the server holds each message exactly once ({copies})")
    finally:
        proxy.stop()


# MARK: I5


class RUsage(ctypes.Structure):
    """`struct rusage_info_v0` (<sys/resource.h>): read by `proc_pid_rusage`, which needs the same user and no
    attach, as Activity Monitor reads it."""

    _fields_ = [("uuid", ctypes.c_uint8 * 16), ("user_time", ctypes.c_uint64), ("system_time", ctypes.c_uint64),
                ("pkg_idle_wkups", ctypes.c_uint64), ("interrupt_wkups", ctypes.c_uint64),
                ("pageins", ctypes.c_uint64), ("wired_size", ctypes.c_uint64), ("resident_size", ctypes.c_uint64),
                ("phys_footprint", ctypes.c_uint64), ("proc_start_abstime", ctypes.c_uint64),
                ("proc_exit_abstime", ctypes.c_uint64)]


_LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
_TIMEBASE = (ctypes.c_uint32 * 2)()
ctypes.CDLL("/usr/lib/libSystem.dylib").mach_timebase_info(ctypes.byref(_TIMEBASE))


def rusage(pid: int) -> Dict[str, float]:
    info = RUsage()
    if _LIBPROC.proc_pid_rusage(pid, 0, ctypes.byref(info)) != 0:
        raise Fail(f"proc_pid_rusage({pid}) failed (errno {ctypes.get_errno()})")
    nanos = (info.user_time + info.system_time) * _TIMEBASE[0] / _TIMEBASE[1]
    return {"cpu": nanos / 1e9, "wakeups": float(info.interrupt_wkups), "idle_wakeups": float(info.pkg_idle_wkups),
            "footprint": info.phys_footprint / 1e6, "at": time.monotonic()}


def ps(pid: int) -> str:
    out = subprocess.run(["/bin/ps", "-o", "time=,%cpu=,rss=", "-p", str(pid)], capture_output=True, text=True).stdout
    return " ".join(out.split())


class Top:
    """`top -l` over the window: each pid's CPU, idle-wakeups and power columns per sample, each since the sample
    before. `top` is the window's clock: it ends when the window does. Its IDLEW counts only wakeups that took a
    processor package out of idle, so on a saturated Mac it reads 0 whatever the process does; the kernel's interrupt
    wakeups (`rusage`) count every wakeup and are the figure the row compares."""

    def __init__(self, pids: List[int], seconds: float, interval: int = 10):
        samples = max(2, int(seconds // interval) + 1)
        command = ["/usr/bin/top", "-l", str(samples), "-s", str(interval), "-stats",
                   "pid,command,cpu,idlew,power,threads"]
        for pid in pids:
            command += ["-pid", str(pid)]
        self.pids = pids
        self.process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                        stdin=subprocess.DEVNULL, text=True)
        self.output = ""

    def done(self) -> bool:
        if self.process.poll() is None:
            return False
        self.output = self.process.stdout.read() if self.process.stdout else ""
        return True

    def columns(self) -> Dict[int, List[List[str]]]:
        """Per pid, the rows of every sample after the first (top's first sample has no interval behind it)."""
        found: Dict[int, List[List[str]]] = {pid: [] for pid in self.pids}
        for line in self.output.splitlines():
            fields = line.split()
            if fields and fields[0].isdigit() and int(fields[0]) in found:
                found[int(fields[0])].append(fields)
        return {pid: rows[1:] for pid, rows in found.items()}


def summarise_top(rows: List[List[str]]) -> str:
    def number(text: str) -> float:
        try:
            return float(text.rstrip("+-"))
        except ValueError:
            return 0.0

    if not rows:
        return "top printed no sample"
    cpu = [number(r[-4]) for r in rows]
    idlew = [number(r[-3]) for r in rows]
    power = [number(r[-2]) for r in rows]
    return (f"top -l: CPU mean {sum(cpu) / len(cpu):.2f}% max {max(cpu):.1f}%, idle wakeups {sum(idlew):.0f} in "
            f"{len(rows)} samples, power mean {sum(power) / len(power):.2f}, threads {rows[-1][-1]}")


def idle_window_opens(in_flight: List[Exchange], recent: List[Exchange], owned_since: float, now: float,
                      lists_changed_at: Optional[float] = None) -> bool:
    """Whether an idle window may start at `now` for an owner first seen holding the account at `owned_since`, with the
    exchanges the proxy has `in_flight` and those that arrived in the last `QUIET_SECONDS` (`recent`).

    It opens only once the owner's take-over is behind it: `QUIET_SECONDS` since the owner took the account (the reads a
    take-over makes once, the server's facts and the backup version, and its catch-up, are not idle traffic, ES-B12);
    nothing but long polls in the last `QUIET_SECONDS`; a long poll the owner sent open; and no long poll sent before
    the owner took the account still open. A quit app's last long poll stays open at this proxy until the server
    answers it at its timeout, after the app and its connection are gone: counted, it made the window start at the
    very moment of a take-over, before the new owner had sent anything (develop e6cc887e9's table: the agent's
    take-over reads, its CPU and a second open poll all fell inside the window). And `LIST_REST_SECONDS` since the last
    sync answer that named anyone in device_lists.changed (`lists_changed_at`): the key query that answer owes goes out
    with the first sync batch past the 60 s the app rests a list it read, so a window opened sooner counted it as idle
    traffic (I5 on 2026-11-29, the frame helper's probe 1129-070913-5252: the query 62 s after the answer)."""
    if now - owned_since < QUIET_SECONDS:
        return False
    if lists_changed_at is not None and now - lists_changed_at < LIST_REST_SECONDS:
        return False
    if any(not exchange.is_sync for exchange in recent):
        return False
    polls = [exchange for exchange in in_flight if exchange.is_sync]
    owners = [poll for poll in polls if poll.arrived >= owned_since]
    earlier = [poll for poll in polls if poll.arrived < owned_since]
    return bool(owners) and not earlier


def settle(t: Row, proxy: HoldingProxy, owner: int, who: str) -> None:
    """Waits until `owner` holds the account store and the idle window may start (`idle_window_opens`)."""
    seen: Dict[str, float] = {}

    def quiet() -> bool:
        if owner not in t.store_writers():
            seen.clear()
            return False
        now = time.monotonic()
        since = seen.setdefault("owned", now)
        return idle_window_opens(proxy.in_flight(), proxy.since(now - QUIET_SECONDS), since, now, proxy.lists_changed_at())

    t.wait(f"{who} to own the account and go idle ({QUIET_SECONDS:g} s after taking it, only its own long poll open, "
           f"no other request for {QUIET_SECONDS:g} s, {LIST_REST_SECONDS:g} s after a sync answer that changed a "
           f"device list)", quiet, 240, interval=1)


def measure(t: Row, proxy: HoldingProxy, processes: Dict[str, int], seconds: float) -> Dict[str, Dict[str, Any]]:
    """One idle window over `processes` (name -> pid): kernel counters, `ps` and `top` at once, and the requests."""
    start = time.monotonic()
    before = {name: rusage(pid) for name, pid in processes.items()}
    ps_before = {name: ps(pid) for name, pid in processes.items()}
    top = Top(list(processes.values()), seconds)
    try:
        t.wait(f"the {seconds:g} s idle window (top -l)", top.done, seconds + 120, interval=1)
    finally:
        if top.process.poll() is None:
            top.process.terminate()
            try:
                top.process.wait(5)
            except subprocess.TimeoutExpired:
                top.process.kill()
    after = {name: rusage(pid) for name, pid in processes.items()}
    end = time.monotonic()
    tops = top.columns()
    figures: Dict[str, Dict[str, Any]] = {}
    for name, pid in processes.items():
        span = after[name]["at"] - before[name]["at"]
        figures[name] = {
            "cpu": 100 * (after[name]["cpu"] - before[name]["cpu"]) / span,
            "wakeups": (after[name]["wakeups"] - before[name]["wakeups"]) / span,
            "idle_wakeups": (after[name]["idle_wakeups"] - before[name]["idle_wakeups"]) / span,
            "footprint": after[name]["footprint"],
            "span": span,
            "top": summarise_top(tops.get(pid, [])),
            "ps": f"ps time,%cpu,rss before “{ps_before[name]}” after “{ps(pid)}”",
        }
    exchanges = proxy.since(start, end)
    figures["requests"] = {"all": exchanges, "span": end - start, "overlap": max_overlap(proxy, start, end)}
    return figures


def max_overlap(proxy: HoldingProxy, start: float, end: float) -> int:
    """The most long polls open at one moment inside the window."""
    with proxy.lock:
        spans = [(e.arrived, e.answered or end) for e in proxy.exchanges if e.is_sync
                 and (e.answered or end) >= start and e.arrived <= end]
    points = sorted([(max(a, start), 1) for a, _ in spans] + [(min(b, end), -1) for _, b in spans])
    most = open_now = 0
    for _, step in points:
        open_now += step
        most = max(most, open_now)
    return most


def judge(t: Row, name: str, figure: Dict[str, Any], cpu_budget: float, wakeup_budget: float,
          failures: List[str]) -> None:
    busy = figure["wakeups"] > BUSY_WAKEUPS or figure["cpu"] > BUSY_CPU
    line = (f"{name}: CPU {figure['cpu']:.3f}% (budget {cpu_budget:g}%), {figure['wakeups']:.2f} wakeups/s "
            f"(row's ceiling {wakeup_budget:g}/s; package-idle wakeups {figure['idle_wakeups']:.2f}/s), footprint "
            f"{figure['footprint']:.0f} MB, over {figure['span']:.0f} s (proc_pid_rusage); {figure['top']}; {figure['ps']}; "
            + ("A BUSY LOOP" if busy else "no busy loop"))
    t.note(line)
    if figure["cpu"] > cpu_budget:
        failures.append(f"{name} used {figure['cpu']:.3f}% CPU idle, over its {cpu_budget:g}%")
    if figure["wakeups"] > wakeup_budget:
        failures.append(f"{name} woke {figure['wakeups']:.2f} times a second idle, over {wakeup_budget:g}"
                        + (" (a busy loop)" if busy else ""))


def judge_requests(t: Row, who: str, requests: Dict[str, Any], failures: List[str]) -> None:
    exchanges: List[Exchange] = requests["all"]
    syncs = [e for e in exchanges if e.is_sync]
    refreshes = sorted(e.arrived for e in exchanges if e.method == "POST" and REFRESH.search(e.path))
    others = sorted({f"{e.method} {ID_IN_PATH.sub('…', e.path)}" for e in exchanges
                     if not e.is_sync and not (e.method == "POST" and REFRESH.search(e.path))})
    periods = math.ceil(requests["span"] / POLL_PERIOD)
    # ES-B12: one long poll per 30 s period, and under tuwunel's presence re-send one immediate repoll per held poll.
    ceiling = 2 * periods + 1
    t.note(f"requests in the {requests['span']:.0f} s window with {who} owning: {len(syncs)} long polls "
           f"(ceiling {ceiling}: one per {POLL_PERIOD:g} s period and one presence repoll each), at most "
           f"{requests['overlap']} open at once, {len(refreshes)} token refreshes"
           + (f" (closest {min(b - a for a, b in zip(refreshes, refreshes[1:])):.0f} s apart)" if len(refreshes) > 1 else "")
           + f", {len(exchanges) - len(syncs) - len(refreshes)} other requests"
           + (f" ({', '.join(others[:6])})" if others else ""))
    if not syncs:
        failures.append(f"no long poll went out in the window with {who} owning: it was not syncing at all")
    if len(syncs) > ceiling:
        failures.append(f"{len(syncs)} long polls in {requests['span']:.0f} s with {who} owning, over {ceiling}")
    if requests["overlap"] > 1:
        failures.append(f"{requests['overlap']} long polls open at once with {who} owning (the owner keeps one, the "
                        f"other process none)")
    if others:
        failures.append(f"{len(others)} kinds of request besides the long poll while idle: {', '.join(others[:6])}")
    close = [round(b - a) for a, b in zip(refreshes, refreshes[1:]) if b - a < REFRESH_SPACING]
    if close:
        failures.append(f"token refreshes {close} s apart with {who} owning, closer than {REFRESH_SPACING:g} s: a refresh "
                        f"loop, not the server's token lifetime")


# The display path, as shipped: a test copy's timer frames would replace the frame scheduler whose idle cost this measures.
@row("I5", "Idle wakeups of app and agent", unlocked=True, frames="display")
def i5(t: Row) -> None:
    seconds = float(os.environ.get("FABRIC_I5_WINDOW", "180"))
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    proxy = proxy_for(t, server)
    try:
        app = t.launch()
        steps.sign_in(t, app, proxy, alice)
        room = bob.create_room(f"Idle room {secrets.token_hex(2)}", invite=[alice.user_id])
        alice.join(room)
        for index in range(3):
            bob.send_text(room, f"before the quiet {index}")
        agent = t.wait("the agent's launchd job to run", t.agent_pid, 60)
        hidden = t.hidden
        t.note(f"app pid {app.pid} ({'windows hidden' if hidden else 'window shown, in the background'}), agent pid "
               f"{agent} (launchd {t.instance.label}); screen {'locked' if kit.screen_locked() else 'unlocked'}; "
               f"window {seconds:g} s per phase")
        failures: List[str] = []

        settle(t, proxy, app.pid, "the app")
        figures = measure(t, proxy, {"the app": app.pid, "the agent (standing by)": agent}, seconds)
        judge(t, "the app (open, nothing happening)", figures["the app"],
              APP_CPU_BUDGET_HIDDEN if hidden else APP_CPU_BUDGET_SHOWN, APP_WAKEUPS_BUDGET, failures)
        judge(t, "the agent (standing by while the app owns)", figures["the agent (standing by)"], AGENT_CPU_BUDGET,
              AGENT_WAKEUPS_BUDGET, failures)
        judge_requests(t, "the app", figures["requests"], failures)

        took = app.quit(timeout=120)
        t.wait("the agent to hold the account store alone", lambda: set(t.store_writers()) == {agent}, 120, interval=1)
        t.check(t.agent_pid() == agent, f"the app quit in {took:.1f} s and the same agent (pid {agent}) took the account")
        settle(t, proxy, agent, "the agent")
        figures = measure(t, proxy, {"the agent (alone)": agent}, seconds)
        judge(t, "the agent (alone, owning the account)", figures["the agent (alone)"], AGENT_CPU_BUDGET,
              AGENT_WAKEUPS_BUDGET, failures)
        judge_requests(t, "the agent", figures["requests"], failures)
        if failures:
            raise Fail("; ".join(failures))
    finally:
        proxy.stop()
