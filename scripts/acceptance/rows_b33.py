"""B33: a short conversation sits at the bottom of its pane, and older messages that load above move no row on screen
(the owner's report of 2026-11-17: one folded line at the top of an empty pane, and every row dropping to the bottom
as older rows arrived).

A proxy in front of the server shapes what the app is first given of one conversation: its first sync answer carries
only the conversation's NEWEST messages (the earlier timeline events are dropped from it, their state events moved into
its state, so membership and names stay whole) and says it is limited, with a `prev_batch` token from `/context` that
points just before those messages, so nothing is lost: the older messages come when the app asks for history. The
proxy holds that history request until the row lets it go. The row reads the window from outside (the transcript's
cells and its scroll area, by Accessibility):
(a) the conversation, NEWEST messages on screen, sits at the bottom of its pane: its newest message ends within
    BOTTOM_SLACK points of the pane's bottom edge;
(b) once the held history is let go and older messages show above, the NEWEST messages are where they were.
On develop (1dd22865e) a conversation shorter than its pane was drawn from the pane's top, so (a) fails, and the rows
dropped as older rows arrived above them, so (b) fails; the fix is `short-content-sits-at-the-bottom` (40b41c0e9).
What the row cannot see: pixels, and the frames between two reads.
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

import kit
import matrix
import rows_a10_b20 as b20
import steps
from kit import Fail, Row, row

# Messages the first sync answer carries of the conversation.
NEWEST = 3
# Messages before them, which the app only gets from history.
OLDER = 40
# How close to the pane's bottom edge the newest message must end, in points.
BOTTOM_SLACK = 12.0
# How far a message on screen may move, in points (frames are whole points).
MOVE_SLACK = 1.0
# The longest the proxy holds a history request if the row never lets it go.
HOLD_BOUND = 60.0


class ShortFirstProxy:
    """The address the app signs in to: forwards everything to the server, except that the first sync answer that
    carries `room` keeps only its last NEWEST timeline events (`keep`), and `/messages` requests for `room` wait until
    `release()`. `asked` counts the history requests that came."""

    def __init__(self, t: Row, upstream_port: int, port: int):
        self.url = f"http://127.0.0.1:{port}"
        self.room: Optional[str] = None
        self.prev_batch: Optional[str] = None
        self.keep: List[str] = []
        self.trimmed = False
        self.released = threading.Event()
        self.asked = 0
        self.lock = threading.Lock()
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def forward(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                path = urllib.parse.urlparse(self.path).path
                if proxy.is_history(path):
                    with proxy.lock:
                        proxy.asked += 1
                    proxy.released.wait(HOLD_BOUND)
                upstream = HTTPConnection("127.0.0.1", upstream_port, timeout=300)
                headers = {k: v for k, v in self.headers.items()
                           if k.lower() not in ("host", "connection", "content-length", "transfer-encoding")}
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
                if path.endswith("/sync") and status == 200:
                    data = proxy.shape(data)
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

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = forward

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                return

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    def expect(self, room: str, keep: List[str], prev_batch: str) -> None:
        """The conversation whose first sync answer is trimmed to the events `keep`, with `prev_batch`."""
        with self.lock:
            self.room, self.keep, self.prev_batch = room, keep, prev_batch

    def is_history(self, path: str) -> bool:
        """Whether `path` asks for history of the conversation the proxy shapes."""
        return self.room is not None and path.endswith("/messages") and self.room in urllib.parse.unquote(path)

    def shape(self, data: bytes) -> bytes:
        with self.lock:
            if self.trimmed or self.room is None:
                return data
        try:
            answer = json.loads(data)
        except ValueError:
            return data
        joined = (answer.get("rooms") or {}).get("join") or {}
        if self.room not in joined:
            return data
        with self.lock:
            joined[self.room] = trimmed(joined[self.room], self.keep, self.prev_batch or "")
            self.trimmed = True
        return json.dumps(answer).encode()

    def release(self) -> None:
        self.released.set()

    def stop(self) -> None:
        self.released.set()
        self.server.shutdown()
        self.server.server_close()


def trimmed(room: Dict[str, Any], keep: List[str], prev_batch: str) -> Dict[str, Any]:
    """A joined room of a sync answer with only the timeline events `keep` (their order kept), the dropped events' state
    moved into the room's state, the timeline limited, and `prev_batch` pointing before the kept events."""
    timeline = room.get("timeline") or {}
    events = timeline.get("events") or []
    kept = [e for e in events if e.get("event_id") in keep]
    dropped_state = [e for e in events if e.get("event_id") not in keep and "state_key" in e]
    state = room.get("state") or {}
    room = dict(room)
    room["state"] = dict(state, events=(state.get("events") or []) + dropped_state)
    room["timeline"] = dict(timeline, events=kept, limited=True, prev_batch=prev_batch)
    return room


def cells(app: kit.App, words: List[str]) -> Tuple[Optional[List[float]], Dict[str, List[float]]]:
    """The transcript's scroll area frame and the frames of its cells holding `words`, from one outside read."""
    tree = app.tree()
    table = next((n for n in tree if n["role"] == "AXTable" and kit.named(n, steps.TRANSCRIPT)), None)
    if table is None:
        return None, {}
    area = next((n for n in tree if n["path"] == table["path"].rsplit("/", 1)[0] and n["role"] == "AXScrollArea"), None)
    found: Dict[str, List[float]] = {}
    for node in tree:
        if node["role"] != "AXCell" or not node["path"].startswith(table["path"] + "/") or not node.get("frame"):
            continue
        label = steps.plain_name(kit.name_of(node))
        for text in words:
            if text in label and node["frame"][3] > 0:
                found[text] = node["frame"]
    return (area or {}).get("frame"), found


def judge(pane: Optional[List[float]], first: Dict[str, List[float]], then: Dict[str, List[float]],
          newest: List[str]) -> List[str]:
    """The problems: (a) the newest message not at the pane's bottom; (b) a message on screen that moved."""
    problems: List[str] = []
    if pane is None or newest[-1] not in first:
        return [f"the transcript or its newest message was not read (pane {pane}, read {sorted(first)})"]
    bottom = pane[1] + pane[3]
    end = first[newest[-1]][1] + first[newest[-1]][3]
    if bottom - end > BOTTOM_SLACK:
        top = first[newest[0]][1] - pane[1] if newest[0] in first else None
        problems.append(f"the conversation does not sit at the bottom of its pane: its newest message ends {bottom - end:g} pt "
                        f"above the pane's bottom edge" + (f", its first shown message {top:g} pt below the top" if top is not None else ""))
    moved = [f"“{w}” from y {first[w][1]:g} to {then[w][1]:g}" if w in then else f"“{w}” is no longer read"
             for w in newest if w in first and (w not in then or abs(then[w][1] - first[w][1]) > MOVE_SLACK)]
    if moved:
        problems.append(f"{len(moved)} of {len(newest)} messages on screen moved when older messages loaded above: "
                        + "; ".join(moved))
    return problems


@row("B33", "A short conversation sits at the bottom of its pane, and older messages loading above move no row on screen",
     unlocked=True)
def b33(t: Row) -> None:
    server = t.server()
    proxy = ShortFirstProxy(t, server.port, t.instance.port_base + 8)
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    name = f"Short {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    older = [f"older {n:02d} {tag}" for n in range(1, OLDER + 1)]
    newest = [f"newest {n} {tag}" for n in range(1, NEWEST + 1)]
    for text in older:
        bob.send_text(room, text)
    kept = [bob.send_text(room, text) for text in newest]
    context = alice.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/context/{matrix.quote(kept[0])}?limit=0")
    proxy.expect(room, kept, context["start"])
    app = t.launch(agent=False)
    steps.sign_in(t, app, b20.Via(proxy.url), alice)
    t.wait(f"the app's first sync of “{name}” trimmed to its {NEWEST} newest messages", lambda: proxy.trimmed, 60)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    t.wait("the newest messages in the transcript", lambda: len(cells(app, newest)[1]) == NEWEST, 30)
    pane, first = cells(app, newest)
    shown_older = cells(app, older)[1]
    t.note(f"the first screen: {NEWEST} newest messages, {len(shown_older)} older ones; the app asked for history "
           f"{proxy.asked} time(s), held")
    proxy.release()
    t.wait("older messages loaded above the newest", lambda: len(cells(app, older)[1]) > 0, 60)
    settled_at = time.monotonic()
    t.wait("the window to settle after older messages arrived", lambda: time.monotonic() - settled_at > 1.5, 5, interval=0.25)
    _, then = cells(app, newest)
    problems = judge(pane, first, then, newest)
    if problems:
        raise Fail(" | ".join(problems))
    t.check(True, f"“{name}” sat at the bottom of its pane with its {NEWEST} newest messages, and older messages that "
                  f"loaded above moved none of them")
