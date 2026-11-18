"""B37. Two "earlier messages are not visible" lines of one conversation are both drawn, each in its place.

The server's spec lets a `/sync` answer leave out `prev_batch` ("no earlier events are available"). When such an answer
does not continue what the app stored (the app lost its sync position and started over, as after `M_UNKNOWN_POS`), DC
7.3 places a "Earlier messages are not visible to you" line after the newest stored message, before the new ones. A
conversation can hold two such lines. Until 2026-11-17 both had one row identity, `boundary(sequence, visibilityLimit)`,
and the message list dropped the second as a repeated row (the transcript's guard, found by `PinsTabCompositionTests`).

tuwunel always sends `prev_batch`, so the row puts an answering proxy between the app and the server
(`HistoryProxy`, the instance's port base + 8): it forwards everything, and, when armed, answers the app's next three
`/sync` requests that name a position with `M_UNKNOWN_POS` (the app gives its position up after three refusals in a
row, `FailurePolicy.positionRejectionLimit`), then cuts the skeleton the app asks for next (its only initial request,
one newest event per room) down to the message bob sent since the arming, without `prev_batch` and not limited, as a
server that has no earlier events would answer. Done twice:
- bob sends three messages, which the app shows;
- armed, bob sends A: the app gives its position up and stores A after a first line;
- armed again, bob sends B: a second line after A.
The transcript must then read, in this order: the three messages, a line, A, a line, B; the two lines are two rows of
the table (Accessibility lists both), and no message is drawn twice. What the proxy refused and cut is noted.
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

    # The app takes its position as lost only after this many refusals in a row (`FailurePolicy.positionRejectionLimit`).
    REFUSALS = 3

    def __init__(self, t: Row, upstream_port: int):
        self.port = t.instance.port_base + 8
        self.url = f"http://127.0.0.1:{self.port}"
        self.lock = threading.Lock()
        self.seen: List[str] = []
        self.refused: List[str] = []
        self.cut: List[Dict[str, Any]] = []
        # Armed: refuse the next REFUSALS `/sync` requests that name a position, then cut the next initial one (the
        # skeleton the app asks for once it has given its position up) for `cut_room` down to `keep`.
        self.refusals_left = 0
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

            def _refuse(self, since: str) -> None:
                proxy.refusals_left -= 1
                proxy.refused.append(since)
                refusal = json.dumps({"errcode": "M_UNKNOWN_POS", "error": "Unknown position"}).encode()
                self._answer(400, refusal, [("Content-Type", "application/json")])

            def _forward(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                path, _, query = self.path.partition("?")
                params = urllib.parse.parse_qs(query)
                since = params.get("since", [None])[0]
                is_sync = path.endswith("/sync")
                with proxy.lock:
                    proxy.seen.append(f"{self.command} {path}")
                    # A retry while the proxy refuses is refused at once, without waiting out a long poll upstream.
                    if is_sync and since is not None and proxy.refusals_left > 0:
                        self._refuse(since)
                        return
                upstream = http.client.HTTPConnection("127.0.0.1", upstream_port, timeout=120)
                headers = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "connection")}
                try:
                    upstream.request(self.command, self.path, body=body or None, headers=headers)
                    answer = upstream.getresponse()
                    data = answer.read()
                    status, answer_headers = answer.status, answer.getheaders()
                finally:
                    upstream.close()
                if is_sync and status == 200:
                    with proxy.lock:
                        # The long poll in flight when the proxy was armed comes back with bob's message: refused too.
                        if since is not None and proxy.refusals_left > 0:
                            self._refuse(since)
                            return
                        if since is None and proxy.cut_room and proxy.refusals_left == 0:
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
        """Refuses the app's next REFUSALS `/sync` requests with a position, then cuts its next initial `/sync` for
        `room` to the messages named with `keep_event()` before that answer comes."""
        with self.lock:
            self.refusals_left = self.REFUSALS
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
        self.cut.append({"room": self.cut_room, "from": before, "kept": [e["event_id"] for e in timeline["events"]]})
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


def break_once(t: Row, app: kit.App, proxy: HistoryProxy, bob: matrix.User, room: str, text: str) -> None:
    """Arms the proxy, bob sends `text`, and waits until the app has given its position up, read the cut skeleton and
    shows `text`. One message a break: after the loss the app asks for a skeleton, which carries one newest event per
    room, then continues from it."""
    cuts = len(proxy.cut)
    proxy.arm(room)
    proxy.keep_event(bob.send_text(room, text))
    t.wait(f"the app gave its position up and read the cut skeleton for “{text}”",
           lambda: len(proxy.cut) > cuts and proxy.cut[-1]["kept"], 90)
    t.wait(f"the transcript shows “{text}”", lambda: any(text in line for line in transcript_lines(app)), 30)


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
    a, b = f"A {tag}", f"B {tag}"
    break_once(t, app, proxy, bob, room, a)
    break_once(t, app, proxy, bob, room, b)
    t.note(f"the proxy refused the positions {proxy.refused} and cut the skeletons: {proxy.cut}")
    texts = transcript_lines(app)
    t.note("transcript rows: " + " / ".join(f"“{x}”" for x in texts))
    lines = [i for i, text in enumerate(texts) if HIDDEN in text]
    words = first + [a, b]
    places = order_of(texts, words)
    t.check(len(proxy.refused) == 2 * HistoryProxy.REFUSALS and len(proxy.cut) == 2,
            f"the proxy broke the sync twice: refused {proxy.refused}, cut {proxy.cut}")
    t.check(all(p >= 0 for p in places), f"every message is shown: {dict(zip(words, places))}")
    t.check(len(lines) == 2, f"the transcript draws two “{HIDDEN}” rows (it drew {len(lines)}, at {lines})")
    if len(lines) == 2:
        t.check(places[2] < lines[0] < places[3] < lines[1] < places[4],
                f"each line sits where the server's history broke: before A and before B (rows {lines}, messages at "
                f"{places})")
    for word in words:
        count = sum(1 for text in texts if word in text)
        if count != 1:
            raise Fail(f"“{word}” is drawn {count} times")
