"""B37. Two "earlier messages are not visible" lines of one conversation are both drawn, each in its place.

The server's spec lets a `/sync` answer leave out `prev_batch` ("no earlier events are available"). When such an answer
does not continue what the app stored (the app lost its sync position and started over, as after `M_UNKNOWN_POS`), DC
7.3 places a "Earlier messages are not visible to you" line after the newest stored message, before the new ones. A
conversation can hold two such lines. Until 2026-11-17 both had one row identity, `boundary(sequence, visibilityLimit)`,
and the message list dropped the second as a repeated row (the transcript's guard, found by `PinsTabCompositionTests`).

tuwunel always sends `prev_batch`, so the row puts an answering proxy between the app and the server
(`HistoryProxy`, the instance's port base + 8): it forwards everything, and, when armed, answers the app's next `/sync`
that names a position with `M_UNKNOWN_POS` and then cuts the app's next initial `/sync` for the room down to the
messages bob sent since the arming, without `prev_batch` and not limited, as a server that has no earlier events
would answer. Done twice:
- bob sends three messages, which the app shows;
- armed, bob sends A1 and A2: the app starts over and stores them after a first line;
- armed again, bob sends B1 and B2: a second line after A2.
The transcript must then read, in this order: the three messages, a line, A1, A2, a line, B1, B2; the two lines are two
rows of the table (Accessibility lists both), and no message is drawn twice. What the proxy refused and cut is noted.
"""

from __future__ import annotations

import http.client
import http.server
import json
import secrets
import threading
import urllib.parse
from typing import Any, Dict, List, Optional, Set

import kit
import matrix
import rows_b7 as b7
import steps
from kit import Fail, Row, row

# The words of the line (L10n timelineHistoryHidden).
HIDDEN = "Earlier messages are not visible to you"


class HistoryProxy:
    """A reverse proxy in front of the row's server that can make one sync break without `prev_batch` (see the module's
    note). Every request's method and path is kept; what it refused and cut is in `refused` and `cut`."""

    def __init__(self, t: Row, upstream_port: int):
        self.port = t.instance.port_base + 8
        self.url = f"http://127.0.0.1:{self.port}"
        self.lock = threading.Lock()
        self.seen: List[str] = []
        self.refused: List[str] = []
        self.cut: List[Dict[str, Any]] = []
        # Armed: refuse the next `/sync` with a position, then cut the next initial one for `room` to `keep`.
        self.refuse_next = False
        self.cut_room: Optional[str] = None
        self.keep: Set[str] = set()
        proxy = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: object) -> None:
                return

            def _answer(self, status: int, data: bytes, headers: List[Any]) -> None:
                self.send_response(status)
                for key, value in headers:
                    if key.lower() not in ("transfer-encoding", "connection", "content-length", "keep-alive"):
                        self.send_header(key, value)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                try:
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    pass  # the app gave up on this request (a long poll it replaced)

            def _forward(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                path, _, query = self.path.partition("?")
                params = urllib.parse.parse_qs(query)
                with proxy.lock:
                    proxy.seen.append(f"{self.command} {path}")
                upstream = http.client.HTTPConnection("127.0.0.1", upstream_port, timeout=120)
                headers = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "connection")}
                try:
                    upstream.request(self.command, self.path, body=body or None, headers=headers)
                    answer = upstream.getresponse()
                    data = answer.read()
                    status, answer_headers = answer.status, answer.getheaders()
                finally:
                    upstream.close()
                if path.endswith("/sync") and status == 200:
                    with proxy.lock:
                        if "since" in params and proxy.refuse_next:
                            proxy.refuse_next = False
                            proxy.refused.append(params["since"][0])
                            refusal = json.dumps({"errcode": "M_UNKNOWN_POS", "error": "Unknown position"}).encode()
                            self._answer(400, refusal, [("Content-Type", "application/json")])
                            return
                        if "since" not in params and proxy.cut_room and not proxy.refuse_next:
                            data = proxy._cut(data)
                self._answer(status, data, answer_headers)

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = _forward

        class Quiet(http.server.ThreadingHTTPServer):
            def handle_error(self, request: object, client_address: object) -> None:
                return  # a long poll the app drops is not the row's evidence

        self.server = Quiet(("127.0.0.1", self.port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    def arm(self, room: str) -> None:
        """Refuses the app's next `/sync` with a position, then cuts its next initial `/sync` for `room` to the messages
        named with `keep()` before that answer comes."""
        with self.lock:
            self.refuse_next = True
            self.cut_room = room
            self.keep = set()

    def keep_event(self, event: str) -> None:
        with self.lock:
            self.keep.add(event)

    def _cut(self, data: bytes) -> bytes:
        """The initial sync `data` with `cut_room`'s timeline cut to `keep`, no `prev_batch`, not limited; disarms."""
        answer = json.loads(data)
        timeline = answer.get("rooms", {}).get("join", {}).get(self.cut_room, {}).get("timeline")
        if timeline is None:
            return data
        before = [e.get("event_id") for e in timeline.get("events", [])]
        timeline["events"] = [e for e in timeline.get("events", []) if e.get("event_id") in self.keep]
        timeline.pop("prev_batch", None)
        timeline["limited"] = False
        self.cut.append({"room": self.cut_room, "from": len(before), "kept": [e["event_id"] for e in timeline["events"]]})
        self.cut_room = None
        return json.dumps(answer).encode()

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


def transcript_lines(app: kit.App) -> List[str]:
    """The transcript's row labels, top to bottom."""
    return b7.transcript_texts(app)


def order_of(texts: List[str], wanted: List[str]) -> List[int]:
    """For each of `wanted`, the index of the first row label holding it (-1 when none)."""
    return [next((i for i, text in enumerate(texts) if word in text), -1) for word in wanted]


def break_once(t: Row, app: kit.App, proxy: HistoryProxy, bob: matrix.User, room: str, words: List[str]) -> None:
    """Arms the proxy, bob sends `words`, and waits until the app has started over and shows the last of them."""
    cuts = len(proxy.cut)
    proxy.arm(room)
    for text in words:
        proxy.keep_event(bob.send_text(room, text))
    t.wait(f"the app refused and started over for “{words[0]}”", lambda: len(proxy.cut) > cuts and proxy.cut[-1]["kept"], 60)
    t.wait(f"the transcript shows “{words[-1]}”", lambda: any(words[-1] in text for text in transcript_lines(app)), 30)


@row("B37", "Two history-hidden lines of one conversation are both drawn", unlocked=True)
def b37(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    proxy = HistoryProxy(t, server.port)
    app = t.launch(agent=False)
    steps.sign_in(t, app, b7.Through(proxy.url), alice)
    tag = secrets.token_hex(2)
    room = steps.open_room(t, app, alice, bob, f"Hidden history {tag}")
    first = [f"before {i} {tag}" for i in (1, 2, 3)]
    for text in first:
        bob.send_text(room, text)
    t.wait("the three first messages shown", lambda: any(first[-1] in text for text in transcript_lines(app)), 30)
    a = [f"A1 {tag}", f"A2 {tag}"]
    b = [f"B1 {tag}", f"B2 {tag}"]
    break_once(t, app, proxy, bob, room, a)
    break_once(t, app, proxy, bob, room, b)
    t.note(f"the proxy refused the positions {proxy.refused} and cut the initial syncs: {proxy.cut}")
    texts = transcript_lines(app)
    t.note("transcript rows: " + " / ".join(f"“{x}”" for x in texts))
    lines = [i for i, text in enumerate(texts) if HIDDEN in text]
    places = order_of(texts, first + a + b)
    t.check(len(proxy.refused) == 2 and len(proxy.cut) == 2,
            f"the proxy broke the sync twice: refused {proxy.refused}, cut {proxy.cut}")
    t.check(all(p >= 0 for p in places), f"every message is shown: {dict(zip(first + a + b, places))}")
    t.check(len(lines) == 2, f"the transcript draws two “{HIDDEN}” rows (it drew {len(lines)}, at {lines})")
    if len(lines) == 2:
        t.check(places[2] < lines[0] < places[3] and places[4] < lines[1] < places[5],
                f"each line sits where the server's history broke: before A1 and before B1 (rows {lines}, messages at "
                f"{places})")
    for word in first + a + b:
        count = sum(1 for text in texts if word in text)
        if count != 1:
            raise Fail(f"“{word}” is drawn {count} times")
