"""F6: agent access works whichever process owns the account.

One approved MCP Python SDK client (`mcp_client.connect`, the test copy's bundled `fabric-mcp`) stays connected for the
whole row while the account's store passes app -> agent (quit) -> app (launch) -> agent (the row's kill of the app) ->
app (launch). In every phase the client reads and sends; right before every hand-over it starts a send that is still in
flight while the owner changes; and a second user streams numbered messages the whole time, which the client follows
with `wait_for_events`, its cursor chained from call to call.

What decides the row, from outside the app:
- who owns the store at each step: the kernel's list of processes holding the account's `store.sqlite` open for
  writing (lsof, as row L3 reads it), sampled as often as lsof answers, and the instance's launchd job for the agent's pid;
- which process sent each message: a small HTTP proxy of the row's own between the test copy and its tuwunel names the
  process behind every send request (lsof on the connection's port);
- what arrived: the server's timeline, read directly by the second user (never through the proxy), and a matrix-nio peer
  of that user syncing on its own device; each message the client sent must be there exactly once, under the event id the
  client was given, or the client must have been told it failed in a way it can act on (and then it is not there);
- that the client never reconnected: one SDK process and one `fabric-mcp` helper process (pid sampled with the store)
  for the whole row, one handshake, and no call answered `client_not_approved` after the approval.

To see the row fail (each must make the row fail; nothing else changes):
- `F6_BREAK=duplicate`: the proxy forwards the send started just before the quit twice, the second time under another
  transaction id, as a sender that retried with a new id would: the server then holds it twice.
- `F6_BREAK=reconnect`: at the launch after the quit the row closes its client and connects a new one, as a client whose
  connection dropped would.
- `F6_BREAK=gap`: the client's cursor is not passed to the wait after the quit (it starts from now), so the messages that
  arrived during the hand-over are never read.

Two diagnostics, each of which always ends the run failed (never the record):
- `F6_SCOPE=read`: approve at Read Only and check everything but the sends (the window cannot raise a client to Read
  and Send through the allowed in-app step yet, defect file f6.md).
- `F6_STALE=1`: go on past an agent that still holds the store beside the app (f6.md 1); the two writers are still
  reported at the end.
"""

from __future__ import annotations

import http.client
import json
import os
import secrets
import socket
import sqlite3
import subprocess
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from datetime import datetime, timedelta
from typing import Any, Callable, Dict, List, Optional, Set, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row

BREAKS = ("", "duplicate", "reconnect", "gap")
ROOM_NAME = "F6 room"
HOP_BY_HOP = {"connection", "keep-alive", "proxy-connection", "transfer-encoding", "te", "trailer", "upgrade",
              "content-length", "host"}
TERMINAL = ("succeeded", "failed", "cancelled")


# MARK: The proxy between the test copy and its server


def parse_send(method: str, path: str) -> Optional[Dict[str, str]]:
    """The room, type and transaction of a `PUT /rooms/{room}/send/{type}/{txn}` request, else None."""
    if method != "PUT":
        return None
    parts = urllib.parse.urlparse(path).path.split("/")
    if "send" not in parts or "rooms" not in parts:
        return None
    at, send_at = parts.index("rooms"), parts.index("send")
    if send_at + 2 >= len(parts) or at + 1 >= len(parts):
        return None
    return {"room": urllib.parse.unquote(parts[at + 1]), "type": urllib.parse.unquote(parts[send_at + 1]),
            "txn": urllib.parse.unquote(parts[send_at + 2])}


def client_process(port: int) -> Optional[int]:
    """The process on this Mac whose TCP connection to the proxy uses local port `port` (the runner excluded), by lsof."""
    out = kit.run(["/usr/sbin/lsof", "-nP", f"-iTCP@127.0.0.1:{port}", "-sTCP:ESTABLISHED", "-F", "p"],
                  check=False, timeout=30).stdout
    for line in out.splitlines():
        if line.startswith("p") and line[1:].isdigit() and int(line[1:]) != os.getpid():
            return int(line[1:])
    return None


class SendProxy:
    """An HTTP/1.1 proxy on one of the instance's ports in front of the row's tuwunel. Every request passes unchanged;
    each send request is recorded with the process that made it. `duplicate` (a text) makes the proxy forward the send
    whose body holds it a second time under another transaction id (only for `F6_BREAK=duplicate`)."""

    def __init__(self, t: Row, upstream: str, port: int):
        parsed = urllib.parse.urlparse(upstream)
        self.upstream = (parsed.hostname or "127.0.0.1", parsed.port or 80)
        self.url = f"http://127.0.0.1:{port}"
        self.sends: List[Dict[str, Any]] = []
        self.duplicate: Optional[str] = None
        self.lock = threading.Lock()
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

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

        self.server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.2}, daemon=True).start()
        t.watches.append(self)

    def handle(self, handler: BaseHTTPRequestHandler) -> None:
        length = handler.headers.get("Content-Length")
        body = handler.rfile.read(int(length)) if length is not None else None
        send = parse_send(handler.command, handler.path)
        entry: Dict[str, Any] = {}
        if send:
            entry = dict(send, at=time.monotonic(), pid=client_process(handler.client_address[1]))
            try:
                entry["body"] = json.loads(body or b"{}").get("body", "")
            except ValueError:
                entry["body"] = ""
            with self.lock:
                self.sends.append(entry)
        answer = self.forward(handler.command, handler.path, handler.headers, body)
        if answer is None:
            handler.close_connection = True
            try:
                handler.connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            return
        status, headers, data = answer
        if send:
            entry["status"] = status
            try:
                entry["event_id"] = json.loads(data).get("event_id")
            except ValueError:
                pass
            if self.duplicate and self.duplicate in entry.get("body", "") and status == 200:
                self.duplicate = None
                again = handler.path.rstrip("/") + "-again"
                copy = self.forward("PUT", again, handler.headers, body)
                entry["duplicated"] = copy[0] if copy else "unreachable"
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

    def forward(self, method: str, path: str, headers: Any, body: Optional[bytes]) -> Optional[Tuple[int, List, bytes]]:
        outgoing = {k: v for k, v in headers.items() if k.lower() not in HOP_BY_HOP}
        connection = http.client.HTTPConnection(*self.upstream, timeout=600)
        try:
            connection.request(method, path, body=body, headers=outgoing)
            response = connection.getresponse()
            return response.status, response.getheaders(), response.read()
        except OSError:
            return None
        finally:
            connection.close()

    def sends_of(self, text: str) -> List[Dict[str, Any]]:
        """The send requests whose body is `text` exactly: another message's text may start with it ("F6 just before the
        launch" and "F6 just before the launch after the kill")."""
        with self.lock:
            return [dict(e) for e in self.sends if e.get("body", "") == text]

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


class ProxiedServer:
    """What steps.sign_in needs of a server: its address, here the proxy's."""

    def __init__(self, url: str):
        self.url = url


# MARK: matrix-nio peer (after rows_l1_l2.py's NioHost)

PEERS = kit.REPO / "Tests" / "Peers"
NIO_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"


class NioPeer:
    """The second user on a device of its own in matrix-nio, syncing in the background; it stops with the row."""

    def __init__(self, t: Row, user: matrix.User):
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
        self.call("open_peer")
        self.call("login", homeserver=user.base, user_id=user.user_id, password=user.password, device_name="nio peer")
        self.call("sync_once", timeout_ms=0)
        self.call("start_sync", timeout_ms=5000)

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

    def call(self, command: str, timeout: float = 90, **args: Any) -> Dict[str, Any]:
        with self.lock:
            self.next_id += 1
            identifier = self.next_id
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps({"id": identifier, "peer": "p1", "cmd": command, "args": args}) + "\n")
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

    def messages(self, room: str) -> List[Dict[str, Any]]:
        """The messages the peer's syncs delivered in `room`, one per event id, oldest first."""
        with self.lock:
            found = [e["data"] for e in self.events if e["event"] == "room_message" and e["data"].get("room_id") == room]
        unique: Dict[str, Dict[str, Any]] = {}
        for event in found:
            unique.setdefault(event.get("event_id", ""), event)
        return list(unique.values())

    def stop(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
                self.process.wait(5)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()
                self.process.wait(5)


# MARK: Who runs what, sampled from outside


class Sampler:
    """As often as lsof answers (every 0.25 s at best; about every 3 s on a fully busy Mac): who holds the account store open for writing (lsof), the agent job's pid (launchd), and
    which `fabric-mcp` processes of the row's bundle run (the client's helper; by executable path)."""

    def __init__(self, t: Row):
        self.t = t
        self.helper = os.path.realpath(t.bundle / "Contents" / "Helpers" / "fabric-mcp")
        self.samples: List[Tuple[float, Dict[int, str]]] = []
        # Each reading's span: lsof lists the writers of some moment between the start and the end of its call, which
        # takes seconds on a busy Mac, so the end alone does not say when the writers it lists held the store.
        self.spans: List[Tuple[float, float, Dict[int, str]]] = []
        self.agents: Set[int] = set()
        self.helpers: Dict[int, float] = {}
        self.running = True
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()
        t.watches.append(self)

    def _run(self) -> None:
        while self.running:
            started = time.monotonic()
            try:
                writers = self.t.store_writers()
                agent = self.t.agent_pid()
                helpers = [p for p in kit.processes_under(self.t.bundle.parent) if kit.executable(p) == self.helper]
            except (kit.SetupError, OSError, subprocess.SubprocessError):
                time.sleep(0.25)
                continue
            now = time.monotonic()
            self.samples.append((now, writers))
            self.spans.append((started, now, writers))
            if agent:
                self.agents.add(agent)
            for pid in helpers:
                self.helpers.setdefault(pid, now)
            time.sleep(0.25)

    def stop(self) -> None:
        self.running = False
        self.thread.join(5)


def held_store_when_sent(spans: List[Tuple[float, float, Dict[int, str]]], at: float, pid: Optional[int]) -> bool:
    """Whether `pid` held the store for writing when its send reached the proxy at `at`, by the store readings around
    it: the last that ended by then, any under way then, or the first that started after it. A reading lists the
    writers of one moment of its span, so one under way at `at` may show the store before or after a hand-over at that
    moment, and the first to start after `at` shows the owner that sent, unless it already gave the store up."""
    before = [writers for _, end, writers in spans if end <= at][-1:]
    during = [writers for start, end, writers in spans if start < at < end]
    after = [writers for start, _, writers in spans if start >= at][:1]
    return any(pid in writers for writers in before + during + after)


def owner_is(t: Row, pid: int) -> bool:
    return set(t.store_writers()) == {pid}


def agent_owns(t: Row) -> Optional[int]:
    agent = t.agent_pid()
    return agent if agent and owner_is(t, agent) else None


def wait_owner(t: Row, what: str, owner: Callable[[], Optional[int]], pids: Callable[[], List[int]],
               timeout: float = 60) -> int:
    """`t.wait` for a new owner; failing, the evidence: the store's writers, the agent job, and the ownership, launch and
    agent-access log lines of the processes involved (by pid; the log names every test copy by one path)."""
    since = datetime.now()
    try:
        return t.wait(what, owner, timeout)
    except Fail as failure:
        involved = sorted({p for p in pids() + [t.agent_pid() or 0] if p})
        lines = []
        if involved:
            entries = t.log(" OR ".join(f"processID == {p}" for p in involved), since=since - timedelta(seconds=5))
            lines = [f"{e.get('timestamp', '')[11:23]} {e.get('processID')} {e.get('category')}: {e['eventMessage'][:150]}"
                     for e in entries if e.get("category") in ("ownership", "launch", "agentAccess")]
        raise Fail(f"{failure}; the store's writers now {t.store_writers()}, agent job pid {t.agent_pid()}, processes "
                   f"{involved}; their ownership and launch log: {' | '.join(lines[-30:]) or 'nothing'}") from None


# MARK: The second user's numbered messages


class Stream:
    """The second user sends "F6 bob <n>" over the API (straight to the server) every 1.5 s from `start` to
    `stop`, keeping each event id the server returned."""

    def __init__(self, bob: matrix.User, room: str):
        self.bob = bob
        self.room = room
        self.sent: List[Tuple[int, str]] = []
        self.errors: List[str] = []
        self.running = False
        self.thread: Optional[threading.Thread] = None

    def start(self) -> None:
        self.running = True
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _run(self) -> None:
        number = 0
        while self.running:
            number += 1
            try:
                self.sent.append((number, self.bob.send_text(self.room, f"F6 bob {number}")))
            except (matrix.MatrixError, OSError) as error:
                self.errors.append(f"{number}: {error}")
            time.sleep(1.5)

    def stop(self) -> None:
        self.running = False
        if self.thread:
            self.thread.join(10)

    def latest(self) -> Optional[str]:
        return self.sent[-1][1] if self.sent else None


# MARK: The client's side


def structured(result: Dict[str, Any]) -> Dict[str, Any]:
    """The structured result of a tool call (or its text block parsed, when only text came)."""
    if isinstance(result.get("structured"), dict):
        return result["structured"]
    for block in result.get("content", []):
        try:
            value = json.loads(block.get("text", ""))
            if isinstance(value, dict):
                return value
        except ValueError:
            continue
    return {}


def error_of(result: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """The `app.fabric/error` object of an error answer ({code, retryable, ...}), or a stand-in holding its text."""
    if not result.get("is_error"):
        return None
    meta = result.get("meta") or {}
    found = meta.get("app.fabric/error") if isinstance(meta, dict) else None
    if isinstance(found, dict):
        return found
    data = structured(result)
    if isinstance(data.get("error"), dict):
        return data["error"]
    text = " ".join(block.get("text", "") for block in result.get("content", []))
    return {"code": None, "text": text[:300]}


def short(value: Any, limit: int = 300) -> str:
    return json.dumps(value)[:limit]


class Agent:
    """The one connected client and what the row asks of it; every answer is kept for the final checks."""

    def __init__(self, t: Row, client: Any, room: str, me: str):
        self.t = t
        self.client = client
        self.room = room
        self.me = me
        self.calls: List[Tuple[str, str, Dict[str, Any]]] = []
        self.cursor: Optional[str] = None
        self.events: List[Dict[str, Any]] = []
        self.sends: Dict[str, Dict[str, Any]] = {}

    def call(self, step: str, name: str, arguments: Dict[str, Any]) -> Dict[str, Any]:
        result = self.client.call(name, arguments)
        self.calls.append((step, name, result))
        self.refuse_unapproved(step, name, result)
        return result

    def refuse_unapproved(self, step: str, name: str, result: Dict[str, Any]) -> None:
        blob = json.dumps(result)
        if "client_not_approved" in blob:
            raise Fail(f"{step}: {name} was answered client_not_approved after the approval (the client was asked to "
                       f"approve again): {short(result)}")

    # Events

    def poll(self, step: str, skip_cursor: bool = False) -> int:
        """Reads every event pending for the client, chaining the cursor; returns how many came."""
        came = 0
        for _ in range(20):
            arguments: Dict[str, Any] = {"timeout_seconds": 0, "max_events": 100, "conversations": [self.room]}
            if self.cursor and not skip_cursor:
                arguments["after"] = self.cursor
            skip_cursor = False
            result = self.call(step, "wait_for_events", arguments)
            data, batch = self.take(step, result)
            came += len(batch)
            if data.get("outcome") != "more_available":
                return came
        return came

    def take(self, step: str, result: Dict[str, Any]) -> Tuple[Dict[str, Any], List[Dict[str, Any]]]:
        """Keeps the events and the cursor of one `wait_for_events` answer."""
        if result.get("is_error"):
            raise Fail(f"{step}: wait_for_events failed: {short(error_of(result))}")
        data = structured(result)
        self.cursor = data.get("cursor") or self.cursor
        batch = data.get("events", [])
        for event in batch:
            event["_step"] = step
        self.events += batch
        return data, batch

    def begin_wait(self, step: str) -> str:
        """Starts a long `wait_for_events` from the current cursor and returns once the SDK wrote it, the call open."""
        handle = f"wait-{len(self.calls)}"
        self.client.command("begin_call", {"handle": handle, "name": "wait_for_events", "arguments": {
            "after": self.cursor, "timeout_seconds": 20, "max_events": 100, "conversations": [self.room]}})
        return handle

    def finish_wait(self, step: str, handle: str) -> int:
        result = self.client.command("await_call", {"handle": handle}, timeout=120)
        self.calls.append((step, "wait_for_events", result))
        self.refuse_unapproved(step, "wait_for_events", result)
        return len(self.take(step, result)[1])

    def start_events(self) -> None:
        """The first wait (no cursor: from now), which hands out the cursor every later wait chains."""
        result = self.call("start", "wait_for_events", {"timeout_seconds": 0, "conversations": [self.room]})
        if result.get("is_error"):
            raise Fail(f"the first wait_for_events failed: {short(error_of(result))}")
        self.cursor = structured(result).get("cursor")
        if not self.cursor:
            raise Fail(f"the first wait_for_events gave no cursor: {short(result)}")

    # Reading

    def read(self, step: str, expect: List[str], timeout: float = 45) -> str:
        """`read_messages` until it holds every event id of `expect`; returns the evidence."""
        last: Dict[str, Any] = {}

        def holds() -> bool:
            nonlocal last
            result = self.call(step, "read_messages", {"conversation": self.room, "limit": 50})
            if result.get("is_error"):
                last = {"error": error_of(result)}
                return False
            last = structured(result)
            ids = {m.get("id") for m in last.get("messages", [])}
            return all(e in ids for e in expect)

        try:
            self.t.wait(f"{step}: read_messages to hold {len(expect)} known messages", holds, timeout, interval=1.0)
        except Fail as failure:
            raise Fail(f"{failure}; the last answer: {short(last, 600)}") from None
        return f"read_messages held the {len(expect)} messages the server had ({len(last.get('messages', []))} read)"

    # Sending

    def begin_send(self, step: str, text: str) -> str:
        """Starts `send_message` and returns once the SDK wrote the request, the call still open."""
        rid = f"f6-{secrets.token_hex(6)}"
        self.sends[text] = {"step": step, "rid": rid, "answers": []}
        handle = f"send-{len(self.sends)}"
        self.sends[text]["handle"] = handle
        written = self.client.command("begin_call", {"handle": handle, "name": "send_message", "arguments": {
            "conversation": self.room, "markdown": text, "client_request_id": rid}})
        self.t.note(f"{step}: send_message of “{text}” started (written to the helper: {written.get('written')})")
        return text

    def finish_send(self, text: str, timeout: float = 120) -> Dict[str, Any]:
        """The begun call's answer, then `get_operation` until the operation ends; a retryable failure is retried once
        with the same client_request_id, as a client acting on it would. Returns the last report."""
        record = self.sends[text]
        result = self.client.command("await_call", {"handle": record["handle"]}, timeout=timeout)
        self.calls.append((record["step"], "send_message", result))
        self.refuse_unapproved(record["step"], "send_message", result)
        return self.settle(text, result, timeout)

    def send(self, step: str, text: str) -> Dict[str, Any]:
        self.begin_send(step, text)
        return self.finish_send(text)

    def settle(self, text: str, result: Dict[str, Any], timeout: float) -> Dict[str, Any]:
        record = self.sends[text]
        record["answers"].append(result)
        deadline = time.monotonic() + timeout
        retried = False
        while True:
            error = error_of(result)
            report = structured(result)
            if error is not None:
                if error.get("retryable") and not retried:
                    retried = True
                    self.t.note(f"{record['step']}: send_message of “{text}” answered {short(error, 200)}; retried with "
                                f"the same client_request_id")
                    result = self.call(record["step"], "send_message", {
                        "conversation": self.room, "markdown": text, "client_request_id": record["rid"]})
                    record["answers"].append(result)
                    continue
                record["final"] = {"error": error}
                return record["final"]
            state = report.get("state")
            if state in TERMINAL or time.monotonic() > deadline:
                record["final"] = report
                return report
            handle = report.get("operation")
            if not handle:
                record["final"] = report
                return report
            time.sleep(0.5)
            result = self.call(record["step"], "get_operation", {"operation": handle})
            record["answers"].append(result)


def handshakes(client: Any) -> int:
    """How many handshakes (`initialize` or `server/discover` results) the server wrote to this client."""
    return sum(1 for line in client.lines() if line.get("method") in ("initialize", "server/discover")
               and "result" in line.get("message", {}))


def timeline(reader: matrix.User, room: str) -> List[Dict[str, Any]]:
    """Every event of `room` the server holds, read directly by `reader` (never through the proxy), page by page."""
    events: List[Dict[str, Any]] = []
    token = ""
    for _ in range(50):
        query = "dir=b&limit=100" + (f"&from={urllib.parse.quote(token)}" if token else "")
        page = reader.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?{query}")
        events += page.get("chunk", [])
        token = page.get("end", "")
        if not page.get("chunk") or not token:
            break
    return events


def access_requests(t: Row) -> Optional[int]:
    """The rows of `access_request` in the agent's database (read-only), or None when there is none to read."""
    for path in t.root.rglob("agent.sqlite"):
        try:
            with sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=5) as db:
                return int(db.execute("select count(*) from access_request").fetchone()[0])
        except sqlite3.Error:
            continue
    return None


# MARK: The row


@row("F6", "It works whichever process owns the account", unlocked=True)
def f6(t: Row) -> None:
    import mcp_client  # the F1/F2 helper's shared client; imported here so the other rows load without it

    # F6_SCOPE=read: approve at Read Only and check everything but the sends; such a run always ends failed.
    sending = os.environ.get("F6_SCOPE", "send") != "read"
    # F6_STALE=1: a diagnostic that goes on past an agent still holding the store beside the app (f6.md 1); the two
    # writers are still reported at the end, so such a run always ends failed.
    stale = os.environ.get("F6_STALE") == "1"
    breaking = os.environ.get("F6_BREAK", "")
    if breaking not in BREAKS:
        raise kit.SetupError(f"F6_BREAK must be one of {BREAKS}, not {breaking!r}")
    if breaking:
        t.note(f"F6_BREAK={breaking}: this run must fail")
    started = time.monotonic()
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    proxy = SendProxy(t, server.url, t.instance.port_base + 5)
    app = t.launch()
    steps.sign_in(t, app, ProxiedServer(proxy.url), alice)
    room = bob.create_room(ROOM_NAME, invite=[alice.user_id])
    alice.join(room)
    nio = NioPeer(t, bob)
    t.wait("the agent's launchd job to run", t.agent_pid, 60)
    t.wait("the app to hold the account store", lambda: owner_is(t, app.pid), 60)
    apps: Dict[int, str] = {app.pid: "app 1"}

    mcp_client.agent_settled(t, app)
    client = mcp_client.connect(t, app)
    client.initialize()
    # Approved at Read Only, then raised in the app's own section: the sheet's Access pop-up cannot be picked yet
    # (agent-access-rows.txt, F3 3).
    mcp_client.approve(t, app, client, "Read Only")
    if sending:
        mcp_client.set_scope(t, app, "Read and Send", status=mcp_client.STATUS["Read Only"])
    else:
        t.note("F6_SCOPE=read: approved at Read Only; no send is made, so this run is never the record")
    requests_at_approval = access_requests(t)
    sampler = Sampler(t)
    first_client = client.process.pid
    me = Agent(t, client, room, alice.user_id)
    me.start_events()
    stream = Stream(bob, room)
    stream.start()
    owners: List[str] = []
    failures: List[str] = []

    def verdict(held: bool, evidence: str) -> None:
        """A final check: noted when it held, kept for the end when it did not, so one run reports every failure."""
        if held:
            t.note(evidence)
        else:
            failures.append(evidence)
            t.note(f"FAILED CHECK: {evidence}")

    def holds(pid: int) -> bool:
        """Whether `pid` holds the store for writing alone, or, under F6_STALE=1, beside nothing but an agent."""
        writers = set(t.store_writers())
        if writers == {pid}:
            return True
        return stale and pid in writers and all(w in sampler.agents or w == t.agent_pid() for w in writers - {pid})

    def phase(name: str, pid: int, role: str) -> None:
        """Confirms the owner from outside, then a read and a send through the client while it owns."""
        writers = t.store_writers()
        t.check(holds(pid), f"{name}: the store is held for writing by {role} (pid {pid}); lsof lists {writers}")
        owners.append(role)
        latest = t.wait(f"{name}: the second user's stream to have sent", stream.latest, 30)
        t.note(f"{name}: {me.read(name, [latest])}")
        if sending:
            report = me.send(name, f"F6 {name} send")
            t.note(f"{name}: send_message ended {short(report, 200)}")
        me.poll(name)

    def handover(name: str, text: str, change: Callable[[], int], role: str) -> int:
        """Starts a send, changes the owner while it is in flight, waits until `role` owns; returns the new owner."""
        me.poll(f"before {name}")
        if sending:
            me.begin_send(f"before {name}", text)
        waiting = me.begin_wait(f"across {name}")
        pid = change()
        came = me.finish_wait(f"across {name}", waiting)
        t.note(f"{name}: the wait_for_events started just before it answered {came} events")
        if sending:
            report = me.finish_send(text)
            t.note(f"{name}: the send started just before it ended {short(report, 200)}")
        return pid

    # 1. The app owns.
    phase("app open", app.pid, "app")

    # 2. app -> agent by Quit.
    if breaking == "duplicate":
        proxy.duplicate = "just before the quit"

    def quit_app() -> int:
        app.quit(timeout=60)
        return wait_owner(t, "the agent to hold the store after the quit", lambda: agent_owns(t), lambda: [app.pid])

    agent1 = handover("the quit", "F6 just before the quit", quit_app, "agent")
    if breaking == "gap":
        # The stream goes on while the client reads nothing; the next wait then starts from now.
        sent = len(stream.sent)
        t.wait("the stream to send two more messages", lambda: len(stream.sent) >= sent + 2, 30)
        me.poll("after the quit, no cursor", skip_cursor=True)
    phase("app quit", agent1, "agent")

    # 3. agent -> app by launch.
    second: Dict[str, kit.App] = {}

    def open_app() -> int:
        second["app"] = t.launch()
        apps[second["app"].pid] = "app 2"
        return wait_owner(t, "the relaunched app to hold the store", lambda: second["app"].pid if holds(
            second["app"].pid) else None, lambda: [second["app"].pid])

    handover("the launch", "F6 just before the launch", open_app, "app")
    if breaking == "reconnect":
        client.close()
        client = mcp_client.connect(t, second["app"])
        client.initialize()
        me.client = client
        t.note("F6_BREAK=reconnect: closed the client and connected a new one after the launch")
    phase("app reopened", second["app"].pid, "app")

    # 4. app -> agent by the row's kill of the app.
    def kill() -> int:
        second["app"].kill()  # the runner's kill -9 of an app the row launched (kit.App.kill)
        return wait_owner(t, "the agent to hold the store after the kill", lambda: agent_owns(t),
                          lambda: [second["app"].pid])

    agent2 = handover("the kill", "F6 just before the kill", kill, "agent")
    phase("app killed", agent2, "agent")

    # 5. agent -> app by launch after the kill.
    third: Dict[str, kit.App] = {}

    def reopen() -> int:
        third["app"] = t.launch()
        apps[third["app"].pid] = "app 3"
        return wait_owner(t, "the app launched after the kill to hold the store", lambda: third["app"].pid if holds(
            third["app"].pid) else None, lambda: [third["app"].pid])

    handover("the launch after the kill", "F6 just before the launch after the kill", reopen, "app")
    phase("app reopened after the kill", third["app"].pid, "app")

    stream.stop()
    sampler.stop()

    # The events: every numbered message of the second user exactly once, in order, nothing reported missing.
    numbers = [n for n, _ in stream.sent]
    wanted = {event_id: n for n, event_id in stream.sent}

    def all_events() -> bool:
        me.poll("final")
        return set(wanted) <= {e.get("event_id") for e in me.events}

    try:
        t.wait(f"the client's events to hold all {len(numbers)} numbered messages", all_events, 60, interval=1.0)
    except Fail:
        pass
    got = [wanted[e["event_id"]] for e in me.events if e.get("kind") == "message" and e.get("event_id") in wanted
           and e.get("revision", "placed") == "placed"]
    missing = sorted(set(numbers) - set(got))
    doubled = sorted({n for n in got if got.count(n) > 1})
    gaps = [e for e in me.events if e.get("kind") == "messages_missing"]
    where = {wanted[e["event_id"]]: e["_step"] for e in me.events if e.get("event_id") in wanted}
    if stream.errors:
        t.note(f"the stream's sends that the server refused: {stream.errors[:5]}")
    steps_seen = sorted(set(where.values()), key=list(where.values()).index)
    verdict(not (missing or doubled or gaps or got != sorted(got)),
            f"the client's events across the hand-overs: {len(numbers)} numbered messages sent, missing "
            f"{missing[:20]}, twice {doubled[:20]}, out of order {got != sorted(got)}, messages_missing events "
            f"{len(gaps)} {short(gaps, 200)}; read by chained waits at {len(steps_seen)} steps")

    # Each message the client sent: once on the server and at the nio peer, under the event id it was given, from
    # the process that owned the store when it went out; or a failure the client can act on and nothing on the server.
    def server_copies(text: str) -> List[Dict[str, Any]]:
        return [e for e in timeline(bob, room) if e.get("sender") == alice.user_id and e.get("type") == "m.room.message"
                and (e.get("content") or {}).get("body") == text]

    def nio_copies(text: str) -> List[Dict[str, Any]]:
        return [e for e in nio.messages(room) if e.get("sender") == alice.user_id and e.get("body") == text]

    agents = sampler.agents | {agent1, agent2}

    def owner_when_sent(send: Dict[str, Any]) -> bool:
        return held_store_when_sent(sampler.spans, send["at"], send.get("pid"))

    for text, record in me.sends.items():
        final = record.get("final", {})
        t.wait(f"the nio peer to have synced up to “{text}”",
               lambda: len(nio_copies(text)) >= len(server_copies(text)), 30)
        on_server, at_nio = server_copies(text), nio_copies(text)
        senders = [(apps.get(e["pid"]) or ("the agent" if e["pid"] in agents else f"pid {e['pid']}"), e.get("status"))
                   for e in proxy.sends_of(text)]
        if len(on_server) > 1 or len(at_nio) > 1:
            verdict(False, f"“{text}” ({record['step']}) is on the server {len(on_server)} times and at the nio peer "
                           f"{len(at_nio)} times; send requests through the proxy: {senders}; the client's last answer "
                           f"{short(final, 300)}")
            continue
        if final.get("state") == "succeeded":
            event_id = (final.get("outcome") or {}).get("event_id")
            answered = [e for e in proxy.sends_of(text) if e.get("status") == 200]
            strangers = [(e.get("pid"), e.get("status")) for e in answered if not owner_when_sent(e)]
            verdict(len(on_server) == 1 and len(at_nio) == 1 and on_server[0]["event_id"] == event_id == at_nio[0].get(
                "event_id") and bool(answered) and not strangers,
                    f"“{text}” ({record['step']}): succeeded as {event_id}; the server and the nio peer each hold it once "
                    f"under that id; sent by {senders}, "
                    + (f"each send by the store's writer at the time" if answered and not strangers else
                       f"BUT sent by a process that did not hold the store then: {strangers}" if strangers else
                       "BUT the proxy saw no answered send of it"))
            continue
        error = final.get("error") or final.get("failure")
        actionable = isinstance(error, dict) and bool(error.get("code"))
        if final.get("state") == "failed" or error:
            verdict(actionable and not on_server and not at_nio,
                    f"“{text}” ({record['step']}): the client was told {short(error, 300)}; the server holds it "
                    f"{len(on_server)} times, the nio peer {len(at_nio)} times")
            continue
        verdict(False, f"“{text}” ({record['step']}) never ended for the client: {short(final, 300)}; the server "
                       f"holds it {len(on_server)} times; send requests through the proxy: {senders}")

    # The owner across the row, from the samples: never two writers, and the expected passes.
    plain: List[str] = []
    doubles = [(at, writers) for at, writers in sampler.samples if len(writers) > 1]
    if doubles:
        verdict(False, f"two processes held the account store open for writing at once in {len(doubles)} of "
                       f"{len(sampler.samples)} samples, from {doubles[0][0] - started:.1f} s to "
                       f"{doubles[-1][0] - started:.1f} s into the row: {doubles[0][1]} (apps {sorted(apps)})")
    for at, writers in sampler.samples:
        names = sorted("app" if pid in apps else "agent" if pid in agents else f"pid {pid}" for pid in writers)
        role = "+".join(names)
        if role and (not plain or plain[-1] != role):
            plain.append(role)
    verdict(plain == ["app", "agent", "app", "agent", "app"],
            f"{len(sampler.samples)} store samples: the store passed {' -> '.join(plain)} (apps "
            f"{sorted(apps)}, agent pids {sorted(agents)}); the owner confirmed by lsof at each phase: {owners}")

    # One connection for the whole row.
    helpers = sorted(sampler.helpers)
    alive_helper = [p for p in helpers if kit.alive(p)]
    verdict(len(helpers) == 1 and alive_helper == helpers and client.process.pid == first_client
            and client.process.poll() is None and handshakes(client) == 1,
            f"one SDK client process ({first_client}) and one fabric-mcp helper ({helpers}, still running "
            f"{alive_helper}) for the whole row, {handshakes(client)} handshake; agent pids over the row "
            f"{sorted(agents)}")
    requests_now = access_requests(t)
    verdict(requests_now is None or requests_now == requests_at_approval,
            f"no new approval request after the approval (access_request rows {requests_at_approval} -> {requests_now}); "
            f"{len(me.calls)} calls, none answered client_not_approved")
    t.note(f"the row took {time.monotonic() - started:.0f} s")
    if failures:
        raise Fail(f"{len(failures)} final checks failed: " + " || ".join(failures))
    if not sending:
        raise Fail("every check above held at Read Only (F6_SCOPE=read), but no send was made: the client could not be "
                   "raised to Read and Send through the window (f6.md 1), so this run is not the record")
