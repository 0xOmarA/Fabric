"""The owner's report of 2026-11-17 06:03 as a real-app row: "When I send a message the app flickers for like a few frames
each time. Kind of like the app deleting all that's rendered and re-rendering it."

B30. In a conversation long enough to scroll, open at its newest message, the Mac sends a message through a proxy that
forces the order of the two things that place it, once each way:
- event first: the proxy forwards the send to the server at once but holds the server's answer from the app until it
  has handed the app a sync answer that carries the event, and HOLD seconds more;
- answer first: the proxy hands the app the server's answer at once and holds every sync answer that carries the event
  until HOLD seconds after it.
From before the message is typed until SETTLE seconds after both reached the app, the app reads its timeline's rows at
every tick of a 60 Hz timer on its main run loop, the rate of a test copy's timer frames (`axdrive rows-record`, an
in-app read of the row views, never of pixels: `SuiteRows`), and the row checks every tick:
(a) the three newest older messages each keep their row view (its identity), its configure count and its size, and
    their frames move together, at most once (when the sent message's row arrives below them);
(b) the sent message is exactly one row at every tick once it shows: never none, never two;
(c) the sent message's row draws its text at every tick it exists.
On develop before the fix (b378019f5) the message's row left the list for the frames between the send queue's read and
the window's read of the sync answer that brought the event back, or showed twice, and the row made again drew no text
for a frame: (a), (b) and (c) fail there in both orders, with the ticks named.
What the row cannot see: pixels (a view kept and configured once can still draw wrong), and what happens between two
ticks of its timer, which the window tests (`SendKeepsRowsTests`) read frame by frame.
"""

from __future__ import annotations

import json
import secrets
import threading
import time
import urllib.parse
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional, Tuple

import backends
import kit
import rows_a10_b20 as b20
import steps
from kit import Fail, Row, row

# How long the proxy holds the second of the two answers after it handed over the first.
HOLD = 1.5
# How long the row keeps reading after both reached the app.
SETTLE = 2.0
# Older messages in the conversation, enough to scroll it.
OLDER = 30
# The longest the proxy holds an answer if the other never comes.
HOLD_BOUND = 15.0


class SendOrderProxy:
    """The address the app signs in to: forwards everything to the server, and holds back the answer to the app's next
    message send or the sync answers that carry its event, as `order` says ("event first" or "answer first").
    `delivered` records when the app was handed the send's answer and the first sync answer that carried the event."""

    def __init__(self, t: Row, upstream_port: int, port: int):
        self.url = f"http://127.0.0.1:{port}"
        self.order: Optional[str] = None
        self.event: Optional[str] = None
        self.text: Optional[str] = None
        self.delivered: Dict[str, float] = {}
        self.lock = threading.Condition()
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def read_body(self) -> bytes:
                # A chunked body is read whole and sent on with its length (the proxy of row K11 lost one otherwise).
                if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
                    data = b""
                    while True:
                        size = int(self.rfile.readline().strip().split(b";")[0], 16)
                        if size == 0:
                            self.rfile.readline()
                            return data
                        data += self.rfile.read(size)
                        self.rfile.readline()
                length = int(self.headers.get("Content-Length") or 0)
                return self.rfile.read(length) if length else b""

            def forward(self) -> None:
                body = self.read_body()
                path = urllib.parse.urlparse(self.path).path
                upstream = HTTPConnection("127.0.0.1", upstream_port, timeout=300)
                headers = {k: v for k, v in self.headers.items()
                           if k.lower() not in ("host", "connection", "transfer-encoding", "content-length")}
                if body or self.command in ("POST", "PUT"):
                    headers["Content-Length"] = str(len(body))
                try:
                    upstream.request(self.command, self.path, body=body or None, headers=headers)
                    answer = upstream.getresponse()
                    data = answer.read()
                    status, answer_headers = answer.status, answer.getheaders()
                except OSError as error:
                    data, status, answer_headers = str(error).encode(), 502, []
                finally:
                    upstream.close()
                proxy.hold(self.command, path, status, data)
                try:
                    self.send_response(status)
                    for key, value in answer_headers:
                        if key.lower() not in ("transfer-encoding", "connection", "content-length"):
                            self.send_header(key, value)
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    self.close_connection = True
                proxy.handed(self.command, path, data)

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = forward

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                return

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    def expect(self, order: Optional[str], text: Optional[str] = None) -> None:
        """Holds the next message send's answer or its event's sync answers, as `order` says; `text` is the message's,
        by which a sync answer carries the event before the proxy has the send's answer (`carries_event`)."""
        with self.lock:
            self.order, self.event, self.text, self.delivered = order, None, text, {}

    @staticmethod
    def is_send(method: str, path: str) -> bool:
        return method == "PUT" and "/send/m.room.message/" in path

    def carries_event(self, path: str, data: bytes) -> bool:
        """Whether a sync answer carries the sent event: by its ID, or by its text, since the server's sync can answer
        before the proxy has read the send's answer, and only that sync carries the event (2026-11-18, develop
        12c1d52c04: such a sync went by unheld and unrecorded, and the row waited 45 s for an event already handed)."""
        if not path.endswith("/sync"):
            return False
        if self.event is not None and self.event.encode() in data:
            return True
        return self.text is not None and json.dumps(self.text)[1:-1].encode() in data

    def hold(self, method: str, path: str, status: int, data: bytes) -> None:
        """Waits, before the answer to (`method`, `path`) goes to the app, for what its order says comes first."""
        with self.lock:
            if self.order is None:
                return
            if self.is_send(method, path) and status == 200 and self.event is None:
                self.event = json.loads(data or b"{}").get("event_id")
                self.lock.notify_all()
                if self.order == "event first":
                    self.lock.wait_for(lambda: "event" in self.delivered, HOLD_BOUND)
                    self.lock.wait(HOLD)
            elif self.order == "answer first" and self.carries_event(path, data):
                self.lock.wait_for(lambda: "answer" in self.delivered, HOLD_BOUND)
                self.lock.wait(HOLD)

    def handed(self, method: str, path: str, data: bytes) -> None:
        with self.lock:
            if self.order is None:
                return
            if self.is_send(method, path) and "answer" not in self.delivered:
                self.delivered["answer"] = time.monotonic()
            elif self.carries_event(path, data) and "event" not in self.delivered:
                self.delivered["event"] = time.monotonic()
            self.lock.notify_all()

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


def record(app: kit.App, action: str) -> List[Dict[str, Any]]:
    """Starts the app's per-frame read of its timeline rows, or stops it and returns its ticks (`axdrive rows-record`,
    an in-app read)."""
    if app.socket is None:
        raise kit.SetupError("the rows' per-frame read is in-app: it needs a process the row launched")
    result = app.ax("rows-record", action, check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the app's per-frame read of its rows ({action}): {result.stderr.strip()}")
    step = "the timeline's rows read in-app at every frame"
    if step not in app.row.in_app_steps:
        app.row.in_app_steps.append(step)
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def send(app: kit.App, text: str) -> None:
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")


def matching(rows: List[Dict[str, Any]], text: str) -> List[Dict[str, Any]]:
    return [r for r in rows if text in (r.get("label") or "")]


def judge(ticks: List[Dict[str, Any]], older: List[str], text: str) -> Tuple[List[str], str]:
    """The problems the ticks show, each naming its tick and time, and a summary for the evidence."""
    problems: List[str] = []
    first: Dict[str, Dict[str, Any]] = {}
    moves: List[str] = []
    appeared = None
    previous: Optional[Dict[str, List[float]]] = None
    for tick in ticks:
        at = f"tick {tick['tick']} ({tick['at']:.3f} s)"
        rows = tick["rows"]
        frames: Dict[str, List[float]] = {}
        for words in older:
            found = matching(rows, words)
            if len(found) != 1:
                problems.append(f"{at}: “{words}” is {len(found)} rows")
                continue
            now = found[0]
            frames[words] = now["frame"]
            seen = first.setdefault(words, now)
            if now["view"] != seen["view"]:
                problems.append(f"{at}: “{words}” got another row view")
                first[words] = now
            elif now["configurations"] != seen["configurations"]:
                problems.append(f"{at}: “{words}” was configured again ({seen['configurations']} to {now['configurations']})")
                first[words] = now
            if now["frame"][2:] != seen["frame"][2:]:
                problems.append(f"{at}: “{words}” changed size from {seen['frame'][2:]} to {now['frame'][2:]}")
        if previous is not None and len(frames) == len(older) == len(previous):
            deltas = {round(frames[w][1] - previous[w][1], 1) for w in older}
            if deltas != {0.0}:
                moves.append(f"{at}: {sorted(deltas)}")
        if len(frames) == len(older):
            previous = frames
        sent = matching(rows, text)
        if sent and appeared is None:
            appeared = tick["tick"]
        if appeared is not None and len(sent) != 1:
            problems.append(f"{at}: the sent message is {len(sent)} rows")
        for one in sent:
            if not one.get("text"):
                problems.append(f"{at}: the sent message's row draws no text")
    if len(moves) > 1:
        problems.append(f"the older messages moved {len(moves)} times: {'; '.join(moves[:4])}")
    if appeared is None:
        problems.append("the sent message never showed")
    summary = (f"{len(ticks)} ticks over {ticks[-1]['at'] if ticks else 0:.2f} s; the message showed from tick {appeared}; "
               f"the older messages moved {len(moves)} time(s)")
    return problems, summary


@row("B30", "A send redraws no other message: one row for it, its text drawn, the others kept, in both orders",
     unlocked=True)
def b30(t: Row) -> None:
    server = t.server()
    proxy = SendOrderProxy(t, server.port, t.instance.port_base + 8)
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, b20.Via(proxy.url), alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    tag = secrets.token_hex(2)
    room = steps.open_room(t, app, alice, bob, f"Sends {tag}")
    for number in range(1, OLDER + 1):
        bob.send_text(room, f"older {number:02d} {tag}")
    older = [f"older {number:02d} {tag}" for number in (OLDER - 2, OLDER - 1, OLDER)]
    t.wait("the newest older messages in the window's rows",
           lambda: all(len(matching(record_now(app), words)) == 1 for words in older), 60)
    problems: List[str] = []
    for order in ("event first", "answer first"):
        text = f"sent {order} {tag}"
        proxy.expect(order, text)
        record(app, "start")
        try:
            send(app, text)
            try:
                t.wait(f"the send's answer and its event both handed to the app ({order})",
                       lambda: len(proxy.delivered) == 2, HOLD_BOUND + 30)
            except Fail as failure:
                seen = f"read the send's answer ({proxy.event})" if proxy.event else "saw no answer to a send"
                raise Fail(f"{failure}; the proxy handed the app {sorted(proxy.delivered) or 'neither'} and {seen}") from None
            first = "event" if proxy.delivered["event"] < proxy.delivered["answer"] else "answer"
            settled = time.monotonic()
            t.wait(f"{SETTLE:g} s of frames after both reached the app", lambda: time.monotonic() - settled >= SETTLE,
                   SETTLE + 5, interval=0.25)
        finally:
            ticks = record(app, "stop")
        found, summary = judge(ticks, older, text)
        t.note(f"{order}: the proxy handed the app the {first} first, the other "
               f"{abs(proxy.delivered['event'] - proxy.delivered['answer']):.2f} s later; {summary}")
        if first != order.split()[0]:
            problems.append(f"{order}: the proxy could not force the order (the {first} reached the app first)")
        problems.extend(f"{order}: {p}" for p in found[:12])
        if len(found) > 12:
            problems.append(f"{order}: and {len(found) - 12} more")
        t.wait(f"the server to hold “{text}”", lambda: any(e.get("body") == text for e in alice.texts(room)), 30)
    proxy.expect(None)
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.check(True, "in both orders, the three older messages kept their row views, configure counts and sizes and moved "
            "at most once, and the sent message was one row with its text drawn at every tick")


def record_now(app: kit.App) -> List[Dict[str, Any]]:
    """The timeline's rows as the app draws them now (`axdrive rows`, an in-app read)."""
    result = app.ax("rows", check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the app's read of its rows: {result.stderr.strip()}")
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def transcript_rows(rows: List[Dict[str, Any]], room: str, thread: Optional[str] = None) -> List[Dict[str, Any]]:
    """Recorded rows owned by the room's main transcript or its named thread."""
    return [entry for entry in rows if entry.get("room") == room and entry.get("thread") == thread]
