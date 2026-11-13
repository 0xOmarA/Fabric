"""L1 and L2: a send survives `kill -9` at every point of its way, and sends made while the server is out of reach wait,
survive a quit and go out once and in order when it is back.

Both rows put a small HTTP proxy of their own (`HoldingProxy`) between the app and the instance's server and sign the app
in through it, so every request the app or its background agent makes passes the proxy. The proxy can hold one send's
request before the server sees it, or hold the server's answer after the server stored the event; it can be closed and
reopened on the same port (the server out of reach, the Mac's network untouched); and it names the process behind every
send (`lsof` on the connection's port), so a row says which process finished a send. The server itself is read only
directly, never through the proxy, by a second user over the client-server API and, in an encrypted room, by a
matrix-nio peer that decrypts what the app sent.
"""

from __future__ import annotations

import http.client
import json
import os
import secrets
import signal
import socket
import subprocess
import threading
import time
import urllib.parse
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Callable, Dict, List, Optional, Set, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row

# MARK: The proxy

HOP_BY_HOP = {"connection", "keep-alive", "proxy-connection", "transfer-encoding", "te", "trailer", "upgrade",
              "content-length", "host"}


class Hold:
    """One armed hold: the first send into `room` after arming is held, its request (`stage` "request": the server has
    not seen it) or the server's answer (`stage` "answer": the server stored the event). `release(deliver)` lets it go:
    a held request is then forwarded to the server or dropped, a held answer delivered or dropped (its connection
    closed unanswered)."""

    def __init__(self, room: str, stage: str):
        self.room = room
        self.stage = stage
        self.holding = threading.Event()
        self.released = threading.Event()
        self.deliver = True
        self.entry: Optional[Dict[str, Any]] = None

    def release(self, deliver: bool) -> None:
        self.deliver = deliver
        self.released.set()


class HoldingProxy:
    """An HTTP/1.1 proxy on the instance's port `port` in front of `upstream` (the row's tuwunel)."""

    def __init__(self, t: Row, upstream: str, port: int):
        self.t = t
        parsed = urllib.parse.urlparse(upstream)
        self.upstream = (parsed.hostname or "127.0.0.1", parsed.port or 80)
        self.port = port
        self.url = f"http://127.0.0.1:{port}"
        self.sends: List[Dict[str, Any]] = []
        self.requests = 0
        self.recent: deque = deque(maxlen=400)
        self.hold: Optional[Hold] = None
        self.lock = threading.Lock()
        self.connections: Set[socket.socket] = set()
        self.server: Optional[ThreadingHTTPServer] = None
        self.up()
        t.watches.append(self)

    # Opening and closing

    def up(self) -> None:
        """Listens on the port (again): the server is reachable through the proxy."""
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def setup(self) -> None:
                super().setup()
                with proxy.lock:
                    proxy.connections.add(self.connection)

            def finish(self) -> None:
                with proxy.lock:
                    proxy.connections.discard(self.connection)
                try:
                    super().finish()
                except OSError:
                    pass

            def handle_one_request(self) -> None:
                try:
                    super().handle_one_request()
                except OSError:
                    self.close_connection = True

            def do_GET(self) -> None:  # noqa: N802 - BaseHTTPRequestHandler's naming
                proxy.handle(self)

            do_PUT = do_POST = do_DELETE = do_OPTIONS = do_HEAD = do_PATCH = do_GET  # noqa: N815

            def log_message(self, *args: Any) -> None:
                pass

        server = ThreadingHTTPServer(("127.0.0.1", self.port), Handler)
        server.daemon_threads = True
        threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.2}, daemon=True).start()
        self.server = server

    def down(self) -> None:
        """Stops listening and cuts every open connection: a connection attempt is refused, as when the server is out
        of reach."""
        if self.server is None:
            return
        self.server.shutdown()
        self.server.server_close()
        self.server = None
        with self.lock:
            open_connections = list(self.connections)
            self.connections.clear()
        for connection in open_connections:
            try:
                connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                connection.close()
            except OSError:
                pass

    def stop(self) -> None:
        if self.hold:
            self.hold.release(False)
        self.down()

    # Holding

    def arm(self, room: str, stage: str) -> Hold:
        hold = Hold(room, stage)
        with self.lock:
            self.hold = hold
        return hold

    def _take_hold(self, entry: Dict[str, Any]) -> Optional[Hold]:
        with self.lock:
            hold = self.hold
            if hold is None or hold.entry is not None or entry.get("room") != hold.room:
                return None
            hold.entry = entry
            self.hold = None
            return hold

    # Requests

    def handle(self, handler: BaseHTTPRequestHandler) -> None:
        body = self._read_body(handler)
        path = handler.path
        entry: Dict[str, Any] = {"at": time.monotonic(), "method": handler.command, "path": path}
        send = parse_send(handler.command, path)
        with self.lock:
            self.requests += 1
            self.recent.append(entry)
        if send:
            entry.update(send)
            entry["pid"], entry["command"] = client_process(handler.client_address[1])
            with self.lock:
                self.sends.append(entry)
        hold = self._take_hold(entry) if send else None
        if hold and hold.stage == "request":
            hold.holding.set()
            hold.released.wait()
            if not hold.deliver:
                entry["status"] = "dropped before the server"
                self._cut(handler)
                return
            entry["late"] = True
        answer = self._forward(handler.command, path, handler.headers, body)
        if answer is None:
            entry["status"] = "server unreachable"
            self._cut(handler)
            return
        status, headers, data = answer
        entry["status"] = status
        if status == 200 and send:
            try:
                entry["event_id"] = json.loads(data).get("event_id")
            except ValueError:
                pass
        if hold and hold.stage == "answer":
            hold.holding.set()
            hold.released.wait()
            if not hold.deliver:
                entry["answer"] = "dropped"
                self._cut(handler)
                return
        try:
            # The server's own headers only: send_response would add a second Date and a Server of the proxy's.
            handler.send_response_only(status)
            for key, value in headers:
                if key.lower() not in HOP_BY_HOP:
                    handler.send_header(key, value)
            handler.send_header("Content-Length", str(len(data)))
            handler.end_headers()
            if handler.command != "HEAD":
                handler.wfile.write(data)
            handler.wfile.flush()
        except OSError:
            handler.close_connection = True

    @staticmethod
    def _read_body(handler: BaseHTTPRequestHandler) -> Optional[bytes]:
        length = handler.headers.get("Content-Length")
        if length is not None:
            return handler.rfile.read(int(length))
        if "chunked" in handler.headers.get("Transfer-Encoding", "").lower():
            data = b""
            while True:
                size = int(handler.rfile.readline().strip().split(b";")[0], 16)
                if size == 0:
                    handler.rfile.readline()
                    return data
                data += handler.rfile.read(size)
                handler.rfile.readline()
        return None

    def _forward(self, method: str, path: str, headers: Any, body: Optional[bytes]) -> Optional[Tuple[int, List, bytes]]:
        outgoing = {k: v for k, v in headers.items() if k.lower() not in HOP_BY_HOP}
        connection = http.client.HTTPConnection(*self.upstream, timeout=600)
        try:
            connection.request(method, path, body=body, headers=outgoing)
            response = connection.getresponse()
            data = response.read()
            return response.status, response.getheaders(), data
        except OSError:
            return None
        finally:
            connection.close()

    @staticmethod
    def _cut(handler: BaseHTTPRequestHandler) -> None:
        handler.close_connection = True
        try:
            handler.connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass

    def recent_requests(self, since: float, skip: Tuple[str, ...] = ("/sync",)) -> List[str]:
        """The requests since `since` other than those whose path holds one of `skip`, as "METHOD path -> status"."""
        with self.lock:
            entries = [dict(e) for e in self.recent if e["at"] >= since]
        return [f"{e['method']} {urllib.parse.urlparse(e['path']).path} -> {e.get('status', 'open')}"
                for e in entries if not any(word in e["path"] for word in skip)]

    def sends_into(self, room: str, since: float = 0.0) -> List[Dict[str, Any]]:
        with self.lock:
            return [dict(e) for e in self.sends if e.get("room") == room and e["at"] >= since]


def parse_send(method: str, path: str) -> Optional[Dict[str, str]]:
    """The room, event type and transaction of a `PUT /rooms/{room}/send/{type}/{txn}`, or None for any other
    request."""
    if method != "PUT":
        return None
    parts = urllib.parse.urlparse(path).path.split("/")
    if "rooms" not in parts or "send" not in parts:
        return None
    at = parts.index("rooms")
    send_at = parts.index("send")
    if send_at != at + 2 or len(parts) < send_at + 3:
        return None
    return {"room": urllib.parse.unquote(parts[at + 1]), "type": urllib.parse.unquote(parts[send_at + 1]),
            "txn": urllib.parse.unquote(parts[send_at + 2])}


def client_process(port: int) -> Tuple[Optional[int], str]:
    """The process on this Mac whose TCP connection uses local port `port` (the proxy's own pid excluded), from lsof."""
    out = kit.run(["/usr/sbin/lsof", "-nP", f"-iTCP@127.0.0.1:{port}", "-sTCP:ESTABLISHED", "-F", "pc"],
                  check=False, timeout=30).stdout
    pid, found = None, []
    for line in out.splitlines():
        if line.startswith("p"):
            pid = int(line[1:])
        elif line.startswith("c") and pid is not None and pid != os.getpid():
            found.append((pid, line[1:]))
    return found[0] if found else (None, "")


class ProxiedServer:
    """What steps.sign_in needs of a server: its address, here the proxy's."""

    def __init__(self, url: str):
        self.url = url


# MARK: The agent's processes


class AgentWatch:
    """Notes, twice a second, every pid the instance's agent job runs under, so a send's process can be named."""

    def __init__(self, t: Row):
        self.t = t
        self.pids: Set[int] = set()
        self.running = True
        threading.Thread(target=self._run, daemon=True).start()
        t.watches.append(self)

    def _run(self) -> None:
        while self.running:
            pid = self.t.agent_pid()
            if pid:
                self.pids.add(pid)
            time.sleep(0.5)

    def stop(self) -> None:
        self.running = False


def who(pid: Optional[int], apps: Dict[int, str], agents: AgentWatch) -> str:
    if pid is None:
        return "an unknown process (lsof saw none)"
    if pid in apps:
        return f"{apps[pid]} (pid {pid})"
    if pid in agents.pids or pid == agents.t.agent_pid():
        return f"the background agent (pid {pid})"
    return f"pid {pid}, neither the app nor the agent job"


# MARK: matrix-nio peer (after rows_d1_d2.py's NioHost, which is meant to be copied)

PEERS = kit.REPO / "Tests" / "Peers"
NIO_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"


class NioHost:
    """One nio peer host process for the row; it stops with the row (it adds itself to the row's watches)."""

    def __init__(self, t: Row):
        if not NIO_PYTHON.exists():
            raise kit.SetupError(f"the tools' Python environment is missing ({NIO_PYTHON}); link .tools first")
        self.log_path = t.folder / "nio-host.stderr.log"
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", TMPDIR=str(t.folder) + "/")
        self.process = subprocess.Popen([str(NIO_PYTHON), str(PEERS / "nio" / "peer_host.py")], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=open(self.log_path, "w"), text=True, env=env,
                                        cwd=str(t.folder), start_new_session=True)
        self.answers: Dict[int, Dict[str, Any]] = {}
        self.events: List[Dict[str, Any]] = []
        self.lock = threading.Condition()
        self.next_id = 0
        threading.Thread(target=self._read, daemon=True).start()
        t.watches.append(self)

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            try:
                message = json.loads(line)
            except json.JSONDecodeError:
                continue
            with self.lock:
                if "event" in message:
                    self.events.append(message)
                else:
                    self.answers[message.get("id")] = message
                self.lock.notify_all()

    def call(self, peer: str, command: str, timeout: float = 90, **args: Any) -> Dict[str, Any]:
        with self.lock:
            self.next_id += 1
            identifier = self.next_id
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps({"id": identifier, "peer": peer, "cmd": command, "args": args}) + "\n")
        self.process.stdin.flush()
        deadline = time.monotonic() + timeout
        with self.lock:
            while identifier not in self.answers:
                left = deadline - time.monotonic()
                if left <= 0 or self.process.poll() is not None:
                    tail = self.log_path.read_text()[-600:] if self.log_path.exists() else ""
                    raise Fail(f"nio {command} did not answer within {timeout:g} s: {tail}")
                self.lock.wait(min(left, 0.5))
            answer = self.answers.pop(identifier)
        if not answer.get("ok"):
            raise Fail(f"nio {command} failed: {answer.get('error')}")
        return answer.get("result") or {}

    def open(self, user: matrix.User) -> str:
        """Signs `user` in as a new nio device with its keys uploaded and cross-signed by a new identity of `user`
        (the EI driver), since the app shares room keys only with cross-signed devices by default; returns the peer's
        name."""
        self.call("p1", "open_peer", extensions=[str(PEERS / "EI"), str(PEERS / "sync")])
        self.call("p1", "login", homeserver=user.base, user_id=user.user_id, password=user.password,
                  device_name="nio peer")
        self.call("p1", "sync_once", timeout_ms=0)
        self.call("p1", "ext_ei_verify_drain")  # the EI driver captures to-device events from its first call on
        self.call("p1", "ext_ei_verify_identity", password=user.password)
        return "p1"

    def bodies(self, room: str) -> List[Dict[str, Any]]:
        """The messages the peer's syncs delivered in `room`, decrypted where it could, oldest first."""
        with self.lock:
            return [e["data"] for e in self.events if e["event"] in ("room_message", "undecryptable")
                    and e["data"].get("room_id") == room]

    def stop(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
                self.process.wait(5)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()


# MARK: The server's view


def events_from(reader: matrix.User, room: str, sender: str) -> List[Dict[str, Any]]:
    """`sender`'s message events in `room` as the server holds them (read directly, never through the proxy), oldest
    first."""
    chunk = reader.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?dir=b&limit=200").get("chunk", [])
    return [e for e in reversed(chunk) if e.get("sender") == sender and e.get("type") in ("m.room.message",
                                                                                       "m.room.encrypted")]


# MARK: The window's view

WAITING = ("sending",)
FAILED = ("not sent", "not delivered")


def timeline_cells(tree: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """The cells of the window's tables except the room list's, top to bottom. A timeline message's cell is labelled
    "sender, time, text[, state]"; a room-list cell starts with the room's name, and every room of these rows is named
    "L1 …" or "L2 …", which no sender's name is."""
    return [n for n in tree if n["role"] == "AXCell" and not label(n).startswith(("L1 ", "L2 "))]


def message_rows(app: kit.App, text: str) -> List[Dict[str, Any]]:
    """The timeline cells whose label holds `text`, top to bottom."""
    return [n for n in timeline_cells(app.tree()) if text in label(n)]


def label(node: Dict[str, Any]) -> str:
    """An element's label without the invisible direction marks the app wraps names and numbers in."""
    words = node.get("description", "") or node.get("title", "")
    return words.replace("\u2068", "").replace("\u2069", "")


def state_of(node: Dict[str, Any], text: str) -> str:
    """What a message row's label says after the message: "sending", "not sent …", or "sent" when it says nothing."""
    tail = label(node).split(text, 1)[-1].lower()
    for word in FAILED + WAITING:
        if word in tail:
            return tail.strip(", ")
    return "sent"


def wait_rows(t: Row, app: kit.App, what: str, predicate: Callable[[], Any], timeout: float) -> Any:
    """`t.wait`, failing with the labels of the timeline's rows as the window last showed them."""
    try:
        return t.wait(what, predicate, timeout)
    except Fail as failure:
        tree = app.tree()
        rows = [label(n) for n in timeline_cells(tree)]
        holding = [{k: n.get(k) for k in ("path", "role", "subrole", "title", "description", "value")}
                   for n in tree if any(word in (n.get(k) or "") for word in ("L1 ", "L2 ")
                                        for k in ("title", "description", "value"))]
        raise Fail(f"{failure}; the window's rows: {rows[-8:]}; elements holding the row's texts: {holding[:12]}") from None


def open_room(t: Row, app: kit.App, name: str) -> None:
    steps.wait_shows(t, app, name, timeout=90)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 60, role="AXTextArea", label="Message")


def send(app: kit.App, text: str) -> None:
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")


def kill9(t: Row, app: kit.App) -> None:
    try:
        os.kill(app.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    t.wait(f"the app (pid {app.pid}) to end after kill -9", lambda: not app.alive(), 30)


def poll(predicate: Callable[[], Any], timeout: float, interval: float = 0.5) -> Any:
    """Like `t.wait`, but answers None at the limit instead of failing: for what may or may not happen (the agent
    finishing a send by itself)."""
    deadline = time.monotonic() + timeout
    while True:
        try:
            value = predicate()
            if value:
                return value
        except (matrix.MatrixError, OSError):
            pass
        if time.monotonic() > deadline:
            return None
        time.sleep(interval)


def leaks(t: Row, pids: List[int], words: List[str]) -> List[str]:
    """Unified log entries of `pids` since the row began holding any of `words` (message bodies, the password)."""
    entries = t.log(" OR ".join(f"processID == {pid}" for pid in pids))
    return [f"[{e.get('category')}] {e.get('eventMessage', '')[:160]}" for e in entries
            if any(w in e.get("eventMessage", "") for w in words)]


# MARK: L1


POINTS = (
    ("before", "before the request left (the app's crash point send.afterFreezeBeforePut kills it with SIGKILL)"),
    ("in flight", "while the request was in flight (the proxy held it from the server; kill -9; then the proxy "
                  "delivered it late)"),
    ("answered", "after the server stored the event, before the app saw the answer (the proxy held the answer; "
                 "kill -9; the answer was never delivered)"),
)


@row("L1", "kill -9 during a send: the message is sent once after relaunch", unlocked=True)
def l1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    proxy = HoldingProxy(t, server.url, t.instance.port_base + 7)
    agents = AgentWatch(t)
    nio = NioHost(t)
    peer = nio.open(bob)
    rooms: Dict[str, Tuple[str, str]] = {}
    for kind, encrypted in (("plain", False), ("encrypted", True)):
        name = f"L1 {kind} {secrets.token_hex(2)}"
        room = bob.create_room(name, invite=[alice.user_id], encrypted=encrypted)
        alice.join(room)
        rooms[kind] = (name, room)

    apps: Dict[int, str] = {}
    app: Optional[kit.App] = None
    signed_in = False
    failures: List[str] = []
    sent: List[Tuple[str, str, str]] = []  # (case, room, text) of the cases that passed
    typed: List[Tuple[str, str, str]] = []  # of every case that reached the composer
    for point, how in POINTS:
        for kind in ("plain", "encrypted"):
            case = f"{kind} room, {point}"
            name, room = rooms[kind]
            env = {"FABRIC_CRASH_POINTS": "send.afterFreezeBeforePut=terminate"} if point == "before" else {}
            if app is None or env or not app.alive():
                if env:
                    # A launch with the crash point would die on any earlier send still on its way.
                    on_server = lambda c, r, x: server_copies(alice, bob, nio, peer, r, x,  # noqa: E731
                                                              r == rooms["encrypted"][1]) >= 1
                    if not poll(lambda: all(on_server(*entry) for entry in typed), 120):
                        pending = [c for c, r, x in typed if not on_server(c, r, x)]
                        failures.append(f"{case}: not run, since the sends of {pending} never reached the server")
                        t.note(f"NOT RUN {case}: the sends of {pending} never reached the server")
                        continue
                if app is not None and app.alive():
                    kill9(t, app)  # the previous case's checker, with nothing left to send
                app = t.launch(extra_env=env)
                apps[app.pid] = f"the app killed {point}" + (" (launched with the crash point)" if env else "")
            else:
                apps[app.pid] = f"the app killed {point}"
            if not signed_in:
                device = steps.sign_in(t, app, ProxiedServer(proxy.url), alice)
                t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 90)
                signed_in = True
            try:
                text = f"L1 {case} {secrets.token_hex(4)}"
                typed.append((case, room, text))
                result = l1_case(t, app, proxy, agents, apps, alice, bob, nio, peer, point, kind, name, room, text)
                sent.append((case, room, text))
                t.note(f"{case}: {result}")
            except Fail as failure:
                failures.append(f"{case}: {failure}")
                t.note(f"FAILED {case}: {failure}")
            app = next((a for a in reversed(t.apps) if a.alive()), None)

    # Every message once more, after every later case had time to resend an earlier one.
    for case, room, text in sent:
        copies = server_copies(alice, bob, nio, peer, room, text, rooms["encrypted"][1] == room)
        if copies != 1:
            failures.append(f"{case}: at the end the server holds “{text}” {copies} times")
    pids = list(apps) + sorted(agents.pids)
    found = leaks(t, pids, [text for _, _, text in typed] + [alice.password])
    if found:
        failures.append(f"message text or the password in the unified log: {found[:3]}")
    else:
        t.note(f"no message text or password in the unified log of the app and agent processes {pids}")
    if failures:
        raise Fail("; ".join(failures))


def server_copies(alice: matrix.User, bob: matrix.User, nio: NioHost, peer: str, room: str, text: str,
                  encrypted: bool) -> int:
    """How many times the server holds `text` from alice in `room`: by body in a plain room; in an encrypted room as
    the nio peer decrypts the room's events after a sync."""
    if not encrypted:
        return sum(1 for e in events_from(bob, room, alice.user_id) if e.get("content", {}).get("body") == text)
    nio.call(peer, "sync_once", timeout_ms=0)
    return len({m["event_id"] for m in nio.bodies(room) if m.get("sender") == alice.user_id and m.get("body") == text})


def l1_case(t: Row, app: kit.App, proxy: HoldingProxy, agents: AgentWatch, apps: Dict[int, str], alice: matrix.User,
            bob: matrix.User, nio: NioHost, peer: str, point: str, kind: str, name: str, room: str, text: str) -> str:
    encrypted = kind == "encrypted"
    open_room(t, app, name)
    # Killing the app tests its own send only while it owns the account; otherwise it hands the send to the owner.
    waited = time.monotonic()
    if not poll(lambda: set(t.store_writers()) == {app.pid}, 120):
        raise Fail(f"the app (pid {app.pid}) never came to hold the account store within 120 s of opening the room; "
                   f"it is held by {t.store_writers()} (agent pid {t.agent_pid()})")
    t.note(f"{kind} room, {point}: the app (pid {app.pid}) holds the account store "
           f"({time.monotonic() - waited:.1f} s after the room opened)")
    before = {e["event_id"] for e in events_from(bob, room, alice.user_id)}
    started = time.monotonic()
    hold = proxy.arm(room, "request" if point == "in flight" else "answer") if point != "before" else None
    try:
        send(app, text)
    except Fail:
        if point != "before" or not poll(lambda: not app.alive(), 30):
            raise
        # The crash point killed the app while the driver was still pressing Send (AXError -25204).
    killed = app.pid
    if point == "before":
        t.wait("the app to end itself at send.afterFreezeBeforePut", lambda: not app.alive(), 90)
        early = [e for e in proxy.sends_into(room, started) if e.get("pid") == killed]
        if early:
            raise Fail(f"the app sent {len(early)} request(s) into the room before it died at the crash point: {early}")
    else:
        assert hold is not None
        try:
            t.wait(f"the proxy to hold the send's {hold.stage}", hold.holding.is_set, 90)
        except Fail as failure:
            raise Fail(f"{failure}; the window shows {[label(n) for n in message_rows(app, text)]}; the requests "
                       f"since Send: {proxy.recent_requests(started)[-25:]}") from None
        if hold.entry and hold.entry.get("pid") != killed:
            raise Fail(f"the held send came from {who(hold.entry.get('pid'), apps, agents)}, not the app")
        if point == "answered":
            stored = poll(lambda: [e for e in events_from(bob, room, alice.user_id) if e["event_id"] not in before], 30)
            if not stored:
                raise Fail("the proxy held the answer but the server did not show the event")
        else:
            if [e for e in events_from(bob, room, alice.user_id) if e["event_id"] not in before]:
                raise Fail("the server already held the event while the proxy held the request")
        kill9(t, app)
        hold.release(point == "in flight")

    # The background agent may take the account over and finish the send while the app is gone.
    by_agent = poll(lambda: [e for e in proxy.sends_into(room, started)
                             if e.get("status") == 200 and e.get("pid") != killed], 45)
    relaunched = t.launch()
    apps[relaunched.pid] = "the relaunched app"
    open_room(t, relaunched, name)

    def settled() -> Optional[List[Dict[str, Any]]]:
        rows = message_rows(relaunched, text)
        if len(rows) == 1 and state_of(rows[0], text) == "sent" and server_copies(alice, bob, nio, peer, room, text,
                                                                                  encrypted) >= 1:
            return rows
        return None

    if not poll(settled, 120):
        rows = message_rows(relaunched, text)
        raise Fail(f"after relaunch the window shows {len(rows)} row(s) with the message "
                   f"({[state_of(r, text) for r in rows]}) and the server holds it "
                   f"{server_copies(alice, bob, nio, peer, room, text, encrypted)} times, 120 s on")
    copies = server_copies(alice, bob, nio, peer, room, text, encrypted)
    new = [e for e in events_from(bob, room, alice.user_id) if e["event_id"] not in before]
    if copies != 1 or len(new) != 1:
        raise Fail(f"the server holds the message {copies} times ({len(new)} new events from alice)")
    puts = proxy.sends_into(room, started)
    txns = {e["txn"] for e in puts}
    finished = [e for e in puts if e.get("status") == 200]
    finisher = ", ".join(sorted({who(e.get("pid"), apps, agents) for e in finished})) or "nobody through the proxy"
    if len(txns) != 1:
        raise Fail(f"the sends used {len(txns)} transaction ids, so the server could not tell a retry from a new "
                   f"message: {[(e['txn'], e.get('status'), e.get('pid')) for e in puts]}")
    return (f"killed {dict(POINTS)[point]}; the server holds it once (event {new[0]['event_id']}), the relaunched "
            f"window shows it once as sent; {len(puts)} PUT(s) under one transaction id, answered 200 by the server "
            f"for {finisher}" + ("; the agent had finished it before the relaunch" if by_agent else ""))


# MARK: L2


def offline_said(app: kit.App) -> Optional[str]:
    """The window's sentence that the server is out of reach or the Mac offline, if it shows one."""
    for text in app.texts():
        lowered = text.lower()
        if ("reach" in lowered and "keep trying" in lowered) or "offline" in lowered:
            return text
    return None


@row("L2", "Offline: sends queue and go out on reconnect", unlocked=True)
def l2(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    proxy = HoldingProxy(t, server.url, t.instance.port_base + 7)
    agents = AgentWatch(t)
    name = f"L2 room {secrets.token_hex(2)}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    app = t.launch()
    apps = {app.pid: "the app"}
    steps.sign_in(t, app, ProxiedServer(proxy.url), alice)
    open_room(t, app, name)
    t.wait("the window to show no out-of-reach line while the server answers", lambda: offline_said(app) is None, 60)

    proxy.down()
    went = time.monotonic()
    said = t.wait("the window to say the server is out of reach", lambda: offline_said(app), 120)
    t.note(f"{time.monotonic() - went:.1f} s after the server went out of reach the window says “{said}”")

    texts = [f"L2 queued {i} {secrets.token_hex(3)}" for i in range(3)]
    for text in texts:
        send(app, text)

    def waiting(on: kit.App) -> Optional[List[str]]:
        rows = [message_rows(on, text) for text in texts]
        if not all(len(r) == 1 and state_of(r[0], text) == "sending" for r, text in zip(rows, texts)):
            return None
        tree = [label(n) for n in timeline_cells(on.tree())]
        order = [next(i for i, words in enumerate(tree) if text in words) for text in texts]
        return [label(r[0]) for r in rows] if order == sorted(order) else None

    shown = wait_rows(t, app, "the three messages to stand in the conversation as sending, in order",
                      lambda: waiting(app), 60)
    t.note(f"offline, the conversation shows the three sends in order as waiting: {shown}")
    t.check(not proxy.sends_into(room), "nothing reached the server while it was out of reach")

    took = app.quit(timeout=120)
    t.note(f"Quit took {took:.1f} s" + (" (the known slow quit of L3)" if took > 10 else ""))
    second = t.launch()
    apps[second.pid] = "the relaunched app"
    open_room(t, second, name)
    shown = wait_rows(t, second, "the three messages to stand as sending, in order, after the relaunch",
                      lambda: waiting(second), 90)
    t.note(f"after Quit and relaunch, still offline, the conversation shows them in order as waiting: {shown}")
    said = t.wait("the relaunched window to say the server is out of reach", lambda: offline_said(second), 120)
    t.note(f"the relaunched window says “{said}”")
    t.check(not proxy.sends_into(room), "still nothing reached the server")

    proxy.up()
    back = time.monotonic()
    on_server = t.wait("the three messages on the server", lambda: (lambda bodies: bodies if all(
        b in bodies for b in texts) else None)([e.get("content", {}).get("body")
                                                for e in events_from(bob, room, alice.user_id)]), 120)
    t.note(f"the server holds all three {time.monotonic() - back:.1f} s after it came back")
    t.wait("the window to stop saying the server is out of reach", lambda: offline_said(second) is None, 60)
    t.note(f"{time.monotonic() - back:.1f} s after the server came back the window's out-of-reach line is gone "
           f"(the app says it is back only by removing the line)")

    def delivered() -> Optional[List[str]]:
        rows = [message_rows(second, text) for text in texts]
        if all(len(r) == 1 and state_of(r[0], text) == "sent" for r, text in zip(rows, texts)):
            return [label(r[0]) for r in rows]
        return None

    shown = wait_rows(t, second, "the window to show each message once, as sent", delivered, 60)
    t.note(f"the window shows each once, as sent: {shown}")
    bodies = [e.get("content", {}).get("body") for e in events_from(bob, room, alice.user_id)]
    ours = [b for b in bodies if b in texts]
    t.check(ours == texts, f"the server holds them exactly once each and in the order they were written: {ours}")
    puts = proxy.sends_into(room)
    finishers = sorted({who(e.get("pid"), apps, agents) for e in puts if e.get("status") == 200})
    t.note(f"{len(puts)} PUT(s) into the room after reconnecting, answered 200 for {', '.join(finishers)}")
    found = leaks(t, list(apps) + sorted(agents.pids), texts + [alice.password])
    t.check(not found, f"no message text or password in the unified log of the app and agent processes"
            + (f": found {found[:3]}" if found else ""))
