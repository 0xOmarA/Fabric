"""D8: nothing is ever sent in clear to an encrypted room.

Alice uses the app; bob (three nio devices over time) and carol (nio) are the room's other members. The app talks to
its server through a small proxy of the row's own (`Proxy`), which passes everything on and lets the row hold the
app's /sync, cut the server off, leave the encryption state out of an invitation, and refuse the one-time keys of one
device. The proxy also records every event the app tries to send, so an event sent in clear is seen even if it never
reaches the server.

Alice sends, through the window, in an encrypted room bob's nio made: text, a reply, an edit, a reaction, a delete, a
thread reply and a file; then text right after carol joined, right after bob's new device joined, with the keys of one
of bob's devices refused, while the server is unreachable (delivered later), right after a relaunch before the first
/sync finishes, in a room just joined whose invitation did not say it is encrypted, and through the agent access
server (the official MCP Python SDK through the bundle's fabric-mcp). At the end every event alice sent to either room
is read from the server and classified:

- `m.room.encrypted`: allowed. Its clear content may hold only algorithm, ciphertext, session_id, the deprecated
  sender_key and device_id, and `m.relates_to`, which the spec requires in clear for every relation (edits, replies,
  threads, reactions). For a reaction that clear `m.relates_to` holds the target's event id and the annotation `key`,
  the emoji itself: the spec leaves both readable by the server. Bob's nio decrypts each one to what was typed.
- `m.room.redaction`: allowed in clear (the server must read it to redact); its reason may not hold typed text.
- `m.room.member` and other state: listed; alice's join is the only state the row makes her send.
- anything else is a clear-text event and fails the row.

Every typed text, the file's name and its contents are then looked for in every event alice sent, in every request
body the app sent through the proxy, in the uploaded file, and in the app's unified log.
"""

from __future__ import annotations

import http.client
import json
import os
import secrets
import socket
import subprocess
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from types import SimpleNamespace
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import mcp_client
import steps
from kit import Fail, Row, row

COMPOSER = "role=AXTextArea;label=Message"

# MARK: The proxy between the app and its server

HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailers", "transfer-encoding",
       "upgrade", "host", "content-length", "accept-encoding"}


def read_chunked(stream) -> bytes:
    body = b""
    while True:
        size = int(stream.readline().strip().split(b";")[0] or b"0", 16)
        if size == 0:
            stream.readline()
            return body
        body += stream.read(size)
        stream.readline()


class Proxy:
    """An HTTP proxy on the instance's port base + 7 in front of the row's tuwunel. The app signs in to it, so every
    request the app makes passes here. It records what each request sent, and can: hold /sync (requests and answers),
    hold /sync from the moment a join of a given room was answered, drop every connection (the server unreachable),
    leave `m.room.encryption` out of the invitation state of given rooms (the spec's stripped state SHOULD carry it,
    so a server may leave it out), and leave given devices out of /keys/claim answers (a device with no one-time keys
    left). It stops with the row (it adds itself to the row's watches, which `Row.clean` stops)."""

    def __init__(self, t: Row, upstream_port: int, port: int):
        self.t = t
        self.upstream = upstream_port
        self.port = port
        self.url = f"http://127.0.0.1:{port}"
        self.lock = threading.Lock()
        self.down = False
        self.sync_open = threading.Event()
        self.sync_open.set()
        self.hold_after_join: Optional[str] = None
        self.strip_invite: set = set()
        self.strip_all_invites = False
        self.refuse_claims: set = set()
        self.requests: List[Dict[str, Any]] = []
        self.dropped = 0
        self.stripped = 0
        self.refused = 0
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                pass

            def do_GET(self) -> None:
                proxy.handle(self)

            do_PUT = do_POST = do_DELETE = do_HEAD = do_OPTIONS = do_GET

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                pass  # a client that drops a kept-alive connection (or the proxy dropping it while down)

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    def stop(self) -> None:
        self.sync_open.set()
        self.server.shutdown()
        self.server.server_close()

    # Control

    def hold_sync(self) -> None:
        self.sync_open.clear()

    def release_sync(self) -> None:
        self.sync_open.set()

    def dump(self, path: Path) -> None:
        """What passed, without bodies: when, method, path, status, held, and the event or to-device type."""
        with self.lock, open(path, "w") as out:
            for r in self.requests:
                line = {"at": round(r["at"] - self.t.started, 2), "method": r["method"], "path": r["path"],
                        "status": r.get("status"), "held": r.get("held", False), "error": r.get("error")}
                for key in ("send", "state", "redact"):
                    if key in r:
                        line[key] = {"room": r[key]["room"], "type": r[key].get("type", "")}
                if "to_device" in r:
                    line["to_device"] = r["to_device"]
                if "upload" in r:
                    line["upload"] = {"content_type": r["upload"]["content_type"], "size": r["upload"]["size"],
                                      "query": r["upload"]["query"]}
                out.write(json.dumps(line) + "\n")

    def sends(self, room: Optional[str] = None, since: float = 0.0) -> List[Dict[str, Any]]:
        """Room event sends the app made (PUT .../send/...), with their status, since `since`."""
        with self.lock:
            return [r for r in self.requests if "send" in r and r["at"] >= since
                    and (room is None or r["send"]["room"] == room)]

    # The work

    @staticmethod
    def abort(h: BaseHTTPRequestHandler) -> None:
        h.close_connection = True
        try:
            h.connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass

    def handle(self, h: BaseHTTPRequestHandler) -> None:
        if self.down:
            self.dropped += 1
            self.abort(h)
            return
        if h.headers.get("Transfer-Encoding", "").lower() == "chunked":
            body = read_chunked(h.rfile)
        else:
            length = int(h.headers.get("Content-Length") or 0)
            body = h.rfile.read(length) if length else b""
        bare = urllib.parse.unquote(h.path.split("?")[0])
        entry: Dict[str, Any] = {"at": time.monotonic(), "method": h.command, "path": bare, "status": None}
        self.describe(entry, h, bare, body)
        with self.lock:
            self.requests.append(entry)
        is_sync = bare.endswith("/sync")
        if is_sync and not self.sync_open.is_set():
            entry["held"] = True
            self.sync_open.wait(300)
        if self.down:
            self.dropped += 1
            self.abort(h)
            return
        headers = {k: v for k, v in h.headers.items() if k.lower() not in HOP}
        connection = http.client.HTTPConnection("127.0.0.1", self.upstream, timeout=200)
        try:
            connection.request(h.command, h.path, body=body if (body or h.command in ("POST", "PUT")) else None,
                               headers=headers)
            response = connection.getresponse()
            data = response.read()
            status, answer_headers = response.status, response.getheaders()
        except OSError as error:
            entry["error"] = str(error)
            status, answer_headers, data = 502, [("Content-Type", "application/json")], b'{"errcode":"M_UNKNOWN"}'
        finally:
            connection.close()
        if is_sync and not self.sync_open.is_set():
            entry["held"] = True
            self.sync_open.wait(300)
        if self.down:
            self.dropped += 1
            self.abort(h)
            return
        if status == 200:
            data = self.rewrite(h.command, bare, data)
        entry["status"] = status
        entry["answer"] = data[:4000] if "send" in entry or "redact" in entry else b""
        try:
            h.send_response(status)
            for key, value in answer_headers:
                if key.lower() not in HOP | {"date", "server"}:
                    h.send_header(key, value)
            h.send_header("Content-Length", str(len(data)))
            h.end_headers()
            if h.command != "HEAD":
                h.wfile.write(data)
        except OSError:
            return
        joined = self.hold_after_join
        if joined and h.command == "POST" and status == 200 and (bare.endswith(f"/join/{joined}")
                                                                 or bare.endswith(f"/rooms/{joined}/join")):
            self.hold_sync()
            entry["held_after"] = True

    def describe(self, entry: Dict[str, Any], h: BaseHTTPRequestHandler, bare: str, body: bytes) -> None:
        parts = bare.split("/")
        if "rooms" in parts:
            at = parts.index("rooms")
            room = parts[at + 1] if len(parts) > at + 1 else ""
            kind = parts[at + 2] if len(parts) > at + 2 else ""
            def payload() -> Any:
                try:
                    return json.loads(body or b"{}")
                except ValueError:
                    return {"_raw": body[:2000].decode(errors="replace")}
            if kind == "send" and h.command == "PUT" and len(parts) > at + 3:
                entry["send"] = {"room": room, "type": parts[at + 3], "body": payload(), "raw": body}
            elif kind == "state" and h.command == "PUT":
                entry["state"] = {"room": room, "type": parts[at + 3] if len(parts) > at + 3 else "", "body": payload()}
            elif kind == "redact" and h.command == "PUT":
                entry["redact"] = {"room": room, "event": parts[at + 3] if len(parts) > at + 3 else "",
                                   "body": payload(), "raw": body}
        if "/media/" in bare and "/upload" in bare and h.command in ("POST", "PUT"):
            query = urllib.parse.parse_qs(urllib.parse.urlsplit(h.path).query)
            entry["upload"] = {"query": {k: v for k, v in query.items() if k != "access_token"},
                               "content_type": h.headers.get("Content-Type", ""), "size": len(body), "body": body}
        if "/sendToDevice/" in bare and h.command == "PUT":
            try:
                messages = json.loads(body or b"{}").get("messages", {})
            except ValueError:
                messages = {}
            entry["to_device"] = {"type": bare.split("/sendToDevice/")[1].split("/")[0],
                                  "to": sorted(f"{u}/{d}" for u, ds in messages.items() for d in ds)}
        if h.command in ("POST", "PUT") and "upload" not in entry and "send" not in entry and "redact" not in entry:
            entry["raw"] = body[:20000]

    def rewrite(self, method: str, bare: str, data: bytes) -> bytes:
        if bare.endswith("/sync") and (self.strip_invite or self.strip_all_invites):
            try:
                answer = json.loads(data)
            except ValueError:
                return data
            changed = False
            for room, invited in answer.get("rooms", {}).get("invite", {}).items():
                if room not in self.strip_invite and not self.strip_all_invites:
                    continue
                events = invited.get("invite_state", {}).get("events", [])
                kept = [e for e in events if e.get("type") != "m.room.encryption"]
                if len(kept) != len(events):
                    invited["invite_state"]["events"] = kept
                    self.stripped += 1
                    changed = True
            return json.dumps(answer).encode() if changed else data
        if bare.endswith("/keys/claim") and method == "POST" and self.refuse_claims:
            try:
                answer = json.loads(data)
            except ValueError:
                return data
            keys = answer.get("one_time_keys", {})
            for user, device in self.refuse_claims:
                if device in keys.get(user, {}):
                    del keys[user][device]
                    self.refused += 1
            return json.dumps(answer).encode()
        return data


# MARK: matrix-nio peers (copied from scripts/acceptance/rows_d1_d2.py, the D1 helper's)

PEERS = kit.REPO / "Tests" / "Peers"
NIO_EXTENSIONS = [PEERS / "EI", PEERS / "sync"]
NIO_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"

# Written into the row's folder and loaded onto every peer: decrypts given raw events with the peer's own sessions.
D8_EXTENSION = '''
import nio


async def ext_d8_decrypt(peer, args):
    """Decrypts each raw m.room.encrypted event of `events` (as the server serves it) with the Megolm sessions the
    peer holds now; answers {event_id: {decrypted, type, content, error}}."""
    client = peer.client
    found = {}
    for raw in args["events"]:
        entry = {"decrypted": False}
        content = dict(raw.get("content", {}))
        if "sender_key" not in content:
            for session in client.olm.inbound_group_store:
                if session.id == content.get("session_id"):
                    content["sender_key"] = getattr(session, "sender_key", "")
        content.setdefault("sender_key", "")
        content.setdefault("device_id", "")
        event = dict(raw, content=content, room_id=args["room"])
        try:
            megolm = nio.MegolmEvent.from_dict(event)
            megolm.room_id = args["room"]
            opened = client.decrypt_event(megolm)
            if opened is None or isinstance(opened, nio.MegolmEvent):
                entry["error"] = "no session"
            else:
                source = getattr(opened, "source", {}) or {}
                entry.update(decrypted=bool(getattr(opened, "decrypted", True)), type=source.get("type"),
                             content=source.get("content"))
        except Exception as error:
            entry["error"] = f"{type(error).__name__}: {error}"
        found[raw["event_id"]] = entry
    return {"events": found}


def register(peer):
    peer.commands["ext_d8_decrypt"] = ext_d8_decrypt
'''


class NioHost:
    """One nio peer host process for the row; every peer of the row lives on it. It stops with the row: it adds itself
    to the row's watches, which `Row.clean` stops. Every request is bounded: one that never answers fails the row."""

    def __init__(self, t: Row):
        if not NIO_PYTHON.exists():
            raise kit.SetupError(f"the tools' Python environment is missing ({NIO_PYTHON}); link .tools first")
        self.t = t
        self.extension = t.folder / "nio_d8"
        self.extension.mkdir(exist_ok=True)
        (self.extension / "ext_d8.py").write_text(D8_EXTENSION)
        self.log_path = t.folder / "nio-host.stderr.log"
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", TMPDIR=str(t.folder) + "/")
        self.process = subprocess.Popen([str(NIO_PYTHON), str(PEERS / "nio" / "peer_host.py")], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=open(self.log_path, "w"), text=True, env=env,
                                        cwd=str(t.folder), start_new_session=True)
        self.answers: Dict[int, Dict[str, Any]] = {}
        self.events: List[Dict[str, Any]] = []
        self.lock = threading.Condition()
        self.next_id = 0
        self.count = 0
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

    def request(self, message: Dict[str, Any], timeout: float) -> Dict[str, Any]:
        with self.lock:
            self.next_id += 1
            identifier = self.next_id
        message["id"] = identifier
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()
        deadline = time.monotonic() + timeout
        with self.lock:
            while identifier not in self.answers:
                left = deadline - time.monotonic()
                if left <= 0 or self.process.poll() is not None:
                    tail = self.log_path.read_text()[-600:] if self.log_path.exists() else ""
                    raise Fail(f"nio {message.get('cmd')} did not answer within {timeout:g} s: {tail}")
                self.lock.wait(min(left, 0.5))
            answer = self.answers.pop(identifier)
        if not answer.get("ok"):
            raise Fail(f"nio {message.get('cmd')} failed: {answer.get('error')}")
        return answer.get("result") or {}

    def open(self, user: matrix.User, device_name: str = "nio peer") -> "NioPeer":
        """A nio peer signed in with `user`'s password as a new device of its own, its keys uploaded."""
        self.count += 1
        peer = NioPeer(self, f"p{self.count}", user)
        self.request({"peer": peer.name, "cmd": "open_peer",
                      "args": {"extensions": [str(e) for e in NIO_EXTENSIONS + [self.extension]]}}, 60)
        peer.device_id = peer.call("login", homeserver=user.base, user_id=user.user_id, password=user.password,
                                   device_name=device_name)["device_id"]
        peer.sync()
        peer.call("ext_ei_verify_drain")  # the EI driver captures to-device events from its first call on
        return peer

    def stop(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
                self.process.wait(5)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()


class NioPeer:
    """One nio device. Its sync is driven by the row (`sync`), never by nio's own loop, because the EI and sync
    extensions sync by themselves and two syncs of one client corrupt it."""

    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host, self.name, self.user, self.user_id = host, name, user, user.user_id
        self.device_id = ""

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.host.request({"peer": self.name, "cmd": command, "args": args}, timeout)

    def sync(self) -> None:
        self.call("sync_once", timeout_ms=0)

    def decrypt(self, room: str, events: List[Dict[str, Any]]) -> Dict[str, Dict[str, Any]]:
        self.sync()
        return self.call("ext_d8_decrypt", room=room, events=events)["events"]

    def wait_decrypt(self, t: Row, room: str, event: Dict[str, Any], what: str, timeout: float = 60) -> Dict[str, Any]:
        """The decryption of `event`, waiting (and syncing) until the peer holds its key."""
        def opened() -> Optional[Dict[str, Any]]:
            got = self.decrypt(room, [event])[event["event_id"]]
            return got if got.get("decrypted") else None
        return t.wait(what, opened, timeout, interval=1.0)


# MARK: The server's view


def room_events(reader: matrix.User, room: str) -> List[Dict[str, Any]]:
    """Every event of `room` the server serves `reader`, state included, oldest first."""
    found: List[Dict[str, Any]] = []
    token = None
    for _ in range(20):
        path = f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?dir=b&limit=100"
        answer = reader.call("GET", path + (f"&from={matrix.quote(token)}" if token else ""))
        chunk = answer.get("chunk", [])
        found += chunk
        token = answer.get("end")
        if not chunk or not token:
            break
    return list(reversed(found))


def sent_by(reader: matrix.User, room: str, sender: str) -> List[Dict[str, Any]]:
    return [e for e in room_events(reader, room) if e.get("sender") == sender]


def wait_new(t: Row, reader: matrix.User, room: str, sender: str, known: set, what: str, timeout: float = 60,
             kind: Optional[str] = None) -> Dict[str, Any]:
    """The first event from `sender` in `room` the server holds that is not in `known` (non-state, of `kind` when
    given); it is added to `known`."""
    def fresh() -> Optional[Dict[str, Any]]:
        for event in sent_by(reader, room, sender):
            if event["event_id"] in known or "state_key" in event:
                continue
            if kind and event.get("type") != kind:
                continue
            return event
        return None
    found = t.wait(f"{what} on the server", fresh, timeout)
    known.add(found["event_id"])
    return found


def fetch_media(user: matrix.User, mxc: str) -> Tuple[bytes, Dict[str, str]]:
    import urllib.request
    server_name, media_id = mxc[len("mxc://"):].split("/", 1)
    for path in (f"/_matrix/client/v1/media/download/{server_name}/{media_id}",
                 f"/_matrix/media/v3/download/{server_name}/{media_id}"):
        request = urllib.request.Request(user.base + path)
        request.add_header("Authorization", "Bearer " + user.token)
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.read(), {k.lower(): v for k, v in response.headers.items()}
        except Exception:  # noqa: BLE001 - try the older endpoint
            continue
    raise Fail(f"the server serves no media for {mxc}")


# MARK: The window


class Pending(Fail):
    """A case the row cannot run because the app offers no way in yet (the reason says what it needs)."""


class Parts:
    """The parts of the row: each runs and notes its evidence; a failing one is kept until `finish`, so one run shows
    every case."""

    def __init__(self, t: Row):
        self.t = t
        self.failed: List[str] = []
        self.pending: List[str] = []
        self.held: List[str] = []

    def wait_for(self, name: str, reason: str) -> None:
        """A case the row cannot run yet: noted, and the row does not pass while one is left."""
        self.pending.append(f"{name}: {reason}")
        self.t.note(f"{name} NOT RUN: {reason}")

    app: Optional[kit.App] = None

    def run(self, name: str, body: Callable[[], str]) -> bool:
        try:
            self.t.note(f"{name}: {body()}")
            self.held.append(name)
            return True
        except Pending as reason:
            self.wait_for(name, str(reason))
            return False
        except Fail as failure:
            self.failed.append(f"{name}: {failure}")
            dumped = ""
            if self.app and self.app.alive():
                path = self.t.folder / f"tree-{len(self.failed):02d}-{name.split()[0]}.jsonl"
                path.write_text("\n".join(json.dumps(n, ensure_ascii=False) for n in self.app.tree()))
                dumped = f" (window tree in {path.name})"
            self.t.note(f"{name} FAILED: {failure}{dumped}")
            return False


def tag() -> str:
    return secrets.token_hex(3)


def main_composer(app: kit.App) -> Optional[Dict[str, Any]]:
    """The conversation's composer (identifier `composer`; its placeholder reads “Reply…” while replying, so not
    found by “Message”), not the thread card's."""
    card = thread_card(app)
    return next((n for n in app.tree() if n["role"] == "AXTextArea" and n.get("identifier") == "composer"
                 and not (card and n["path"].startswith(card["path"] + "/"))), None)


def send(app: kit.App, text: str) -> None:
    composer = app.row.wait("the conversation's composer", lambda: main_composer(app), 30)
    app.set(f"path={composer['path']}", text)
    card = thread_card(app)
    button = app.row.wait("the composer's Send button", lambda: next(
        (n for n in app.tree() if n["role"] == "AXButton" and (n.get("title") == "Send" or n.get("description") == "Send")
         and not (card and n["path"].startswith(card["path"] + "/"))), None), 15)
    app.press(f"path={button['path']}")


def custom_action(node: Dict[str, Any], name: str) -> Optional[str]:
    """The AX action name under which `node` offers the custom action `name` ("Name:<name>\\nTarget:…")."""
    for action in node.get("actions", []):
        if action == name or action.startswith(f"Name:{name}\n") or action == f"Name:{name}":
            return action
    return None


def perform(t: Row, app: kit.App, text: str, title: str) -> None:
    """Performs the timeline row's custom action `title` (Edit, Reply, React, Delete, Reply in Thread) on the row
    showing `text`, as VoiceOver's Actions menu does."""
    def target() -> Optional[Dict[str, Any]]:
        for node in app.tree():
            if text in (node.get("description", "") + node.get("title", "")) and custom_action(node, title):
                return node
        return None
    t.wait(f"a timeline row showing “{text}” offering {title}", target, 30)
    tried = []
    for node in app.tree():
        if text not in (node.get("description", "") + node.get("title", "")):
            continue
        for action in node.get("actions", []):
            if action == title or action.startswith(f"Name:{title}\n") or action == f"Name:{title}":
                done = app.ax("action", f"path={node['path']}", action, check=False)
                if done.returncode == 0:
                    return
                tried.append(f"{node['role']} {node['path']}: {done.stderr.strip().splitlines()[-1][-60:]}")
    raise Fail(f"no copy of the custom action {title} on the row showing “{text}” could be performed: {tried}")


def thread_card(app: kit.App) -> Optional[Dict[str, Any]]:
    return next((n for n in app.tree() if n["role"] == "AXGroup"
                 and (n.get("description") == "Thread" or n.get("description", "").startswith("Thread, "))), None)


def in_card(app: kit.App, role: str, match: Callable[[Dict[str, Any]], bool]) -> Optional[Dict[str, Any]]:
    card = thread_card(app)
    if not card:
        return None
    return next((n for n in app.tree() if n["role"] == role and n["path"].startswith(card["path"] + "/") and match(n)),
                None)


def open_room(t: Row, app: kit.App, name: str, timeout: float = 60) -> None:
    steps.wait_shows(t, app, name, timeout=timeout)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 30, role="AXTextArea", label="Message")


def accept(t: Row, app: kit.App, name: str) -> None:
    steps.wait_shows(t, app, name, timeout=60)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the Accept button of “{name}”", 30, role="AXButton", exact="Accept")
    app.press("role=AXButton;exact=Accept")


def open_add_menu(t: Row, app: kit.App, item: str) -> None:
    """Presses the composer's Add button and, while its menu shows, the item `item` (copied from rows_c1.py: AppKit
    runs the menu inside the press, so the press runs in the background; a test copy is never the active app and its
    menu closes by itself within about two seconds, so the item is pressed as soon as it shows)."""
    press = subprocess.Popen([str(kit.AXDRIVE), "press", str(app.pid), "role=AXButton;exact=Add"],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
    try:
        titles = t.wait("the Add menu", lambda: [n["title"] for n in app.tree(4) if n["role"] == "AXMenuItem"
                                                 and n.get("title")], 20, interval=0.05)
        if item not in titles:
            raise Fail(f"the Add menu offers {', '.join(titles)}, not {item}")
        chosen = app.ax("press", f"role=AXMenuItem;exact={item}", check=False)
        if chosen.returncode != 0:
            raise Fail(f"pressing {item} in the Add menu: {chosen.stderr.strip()} (the menu closed first?)")
    finally:
        try:
            press.wait(30)
        except subprocess.TimeoutExpired:
            press.kill()


def chip(app: kit.App, name: str) -> Optional[Dict[str, Any]]:
    """The composer's attachment chip of `name`: a group labelled "<name>, <kind>, <size>"."""
    return next((n for n in app.tree() if n["role"] == "AXGroup" and n.get("description", "").startswith(name + ",")),
                None)


def attach(t: Row, app: kit.App, item: str, path: Path) -> str:
    """Makes `path` the chooser stand-in's next answer (`FABRIC_SUITE_CHOOSE`, no system panel), picks `item` (Files… or
    Photos…) from the composer's Add menu, waits for its chip and sends."""
    t.choose_files(path)
    open_add_menu(t, app, item)
    shown = t.wait(f"the chip of {path.name} in the composer", lambda: chip(app, path.name), 30)
    app.press("role=AXButton;exact=Send")
    return f"Add › {item} answered by the chooser stand-in with {path.name} (chip “{shown['description']}”), Send"


def png(path: Path, width: int = 320, height: int = 240) -> Path:
    """A noisy RGB picture, big enough that the app may make a thumbnail of it."""
    import struct
    import zlib
    rows = b"".join(b"\x00" + secrets.token_bytes(width * 3) for _ in range(height))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
    return path


def quiet(t: Row, seconds: float, what: str, check: Callable[[], List[Any]]) -> None:
    """Watches for `seconds` that `check` finds nothing (something that must not happen); fails with what it found."""
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        found = check()
        if found:
            raise Fail(f"{what}: {found}")
        time.sleep(1.0)


# MARK: Classification


ENCRYPTED_KEYS = {"algorithm", "ciphertext", "session_id", "sender_key", "device_id", "m.relates_to"}
RELATION_KEYS = {"rel_type", "event_id", "key", "m.in_reply_to", "is_falling_back"}


def classify(event: Dict[str, Any], opened: Dict[str, Any]) -> Tuple[str, Optional[str]]:
    """What `event` is and, when it breaks the rule, why."""
    kind = event.get("type")
    content = event.get("content", {}) or {}
    if (event.get("unsigned") or {}).get("redacted_because"):
        # The server strips a redacted event's content; what it was when sent is checked by the delete case and by
        # the proxy's record of every send.
        return f"redacted {kind}", None if kind == "m.room.encrypted" else (
            f"the deleted {event['event_id']} was sent as {kind}, not m.room.encrypted")
    if "state_key" in event:
        if kind == "m.room.member":
            return f"state {kind} ({content.get('membership')})", None
        return f"state {kind}", f"alice sent the state event {kind} {event['event_id']}"
    if kind == "m.room.redaction":
        reason = content.get("reason")
        return f"redaction of {content.get('redacts') or event.get('redacts')}", (
            f"the redaction {event['event_id']} carries a reason in clear: {reason!r}" if reason else None)
    if kind != "m.room.encrypted":
        return f"CLEAR {kind}", f"{event['event_id']} is a clear {kind}: {json.dumps(content)[:300]}"
    extra = set(content) - ENCRYPTED_KEYS
    if extra:
        return "encrypted", f"{event['event_id']} carries clear fields beside the ciphertext: {sorted(extra)}"
    if content.get("algorithm") != "m.megolm.v1.aes-sha2":
        return "encrypted", f"{event['event_id']} uses {content.get('algorithm')}"
    relation = content.get("m.relates_to") or {}
    if set(relation) - RELATION_KEYS:
        return "encrypted", f"{event['event_id']}'s clear m.relates_to holds {sorted(set(relation) - RELATION_KEYS)}"
    if not opened.get("decrypted"):
        return "encrypted, NOT DECRYPTED", f"bob's nio cannot decrypt {event['event_id']}: {opened.get('error')}"
    inner = opened.get("content") or {}
    label = f"{opened.get('type')}"
    rel = relation.get("rel_type") or ("reply" if relation.get("m.in_reply_to") else "")
    if rel:
        label += f"/{rel}"
    if inner.get("msgtype"):
        label += f"/{inner['msgtype']}"
    if relation.get("rel_type") == "m.annotation":
        label += f" key {relation.get('key')} (clear, as the spec has it)"
    return f"encrypted {label}", None


# MARK: The row


@row("D8", "Nothing is ever sent in clear to an encrypted room", unlocked=True)
def d8(t: Row) -> None:
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    proxy = Proxy(t, server.port, t.instance.port_base + 7)
    host = NioHost(t)
    bob1 = host.open(bob, device_name="bob's laptop")
    # Fabric's default policy shares room keys only with devices their owner signed (row D6), so bob's laptop publishes
    # his cross-signing identity and signs itself, and signs each later device of his that should get keys.
    identity = bob1.call("ext_ei_verify_identity", password=bob.password)
    t.note(f"bob's laptop ({bob1.device_id}) published his cross-signing identity (master {identity['master'][:8]}…) "
           f"and signed itself")
    parts = Parts(t)
    typed: List[str] = []  # every text the row makes alice send; none may appear in clear
    folder = t.folder / "files"
    folder.mkdir()
    attachment = folder / f"secret-plans-{tag()}.txt"
    marker = f"attachment body {secrets.token_hex(8)}"
    attachment.write_text(marker + "\n")
    run_parts(t, server, proxy, host, bob1, alice, bob, carol, parts, typed, attachment, marker)


def run_parts(t: Row, server: kit.Server, proxy: Proxy, host: NioHost, bob1: NioPeer, alice: matrix.User,
              bob: matrix.User, carol: matrix.User, parts: Parts, typed: List[str], attachment: Path,
              marker: str) -> None:
    app = t.launch(agent=False, extra_env=t.choose_files())
    parts.app = app
    device = steps.sign_in(t, app, SimpleNamespace(url=proxy.url), alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    t.note(f"the app signed in to {proxy.url}, the row's proxy in front of tuwunel on {server.url}; its device is "
           f"{device}")

    name = f"Sealed {tag()}"
    room = bob1.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    accept(t, app, name)
    t.wait("alice's join", lambda: bob.membership(room, alice.user_id) == "join", 30)
    app.wait_for(f"the composer of “{name}”", 30, role="AXTextArea", label="Message")
    algorithm = bob.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.encryption")["algorithm"]
    t.note(f"bob's nio made “{name}” ({room}) with {algorithm} and invited alice; the window accepted")
    known: set = set()
    expect: Dict[str, str] = {}  # event id -> what alice typed for it (the decrypted body must hold it)
    rooms = {room: name}

    theirs = f"bob asks {tag()}"
    bob1.call("send_text", room=room, body=theirs)
    steps.wait_shows(t, app, theirs, timeout=60)

    def text_part(label: str, words: str, how: Callable[[], None], kind: str = "m.room.encrypted",
                  target: str = "", peer: Optional[NioPeer] = None) -> Callable[[], str]:
        def body() -> str:
            typed.append(words)
            how()
            event = wait_new(t, bob, target or room, alice.user_id, known, label)
            expect[event["event_id"]] = words
            opened = (peer or bob1).wait_decrypt(t, target or room, event, f"{label}: nio decrypts it")
            inner = json.dumps(opened.get("content"), ensure_ascii=False)
            if words not in inner:
                raise Fail(f"{event['event_id']} ({event['type']}) decrypts to {inner[:200]}, without “{words}”")
            return f"{event['event_id']} is {event['type']} and decrypts at {(peer or bob1).name} to " \
                   f"{opened.get('type')} holding “{words}”"
        return body

    first = f"plain words {tag()}"
    parts.run("text", text_part("the text", first, lambda: send(app, first)))
    steps.wait_shows(t, app, first, timeout=30)

    reply = f"a reply {tag()}"

    def do_reply() -> None:
        perform(t, app, theirs, "Reply")
        t.wait("the composer to show the reply", lambda: steps.shows(app, "Replying to"), 15)
        send(app, reply)
    parts.run("reply", text_part("the reply", reply, do_reply))

    edited = f"plain words, edited {tag()}"

    def do_edit() -> None:
        perform(t, app, first, "Edit")
        editor = t.wait("the inline editor (“Edit message”)", lambda: next(
            (n for n in app.tree() if n["role"] == "AXTextArea" and n.get("description") == "Edit message"), None), 20)
        app.set(f"path={editor['path']}", edited)
        app.press("role=AXButton;exact=Save")
    def edit() -> str:
        try:
            return text_part("the edit", edited, do_edit)()
        except Fail as failure:
            if "custom action Edit" in str(failure) and "-25200" in str(failure):
                raise Pending("the row's Edit action answers AXError -25200 and opens no editor (messages.md entry 4); "
                              "waits for branch ax-timeline") from None
            raise
    parts.run("edit", edit)

    def react() -> str:
        perform(t, app, theirs, "React")
        t.wait("the emoji picker", lambda: app.find(label="Search all emoji"), 15)
        app.set("role=AXTextField;label=Search all emoji", "👍")
        choice = next((n for n in app.tree() if n["role"] in ("AXButton", "AXCell", "AXImage", "AXStaticText")
                       and ("👍" in (n.get("description", "") + n.get("title", ""))
                            or "thumbs up" in n.get("description", "").lower())), None)
        if choice:
            app.press(f"path={choice['path']}")
            how = f"the picker's {choice['role']} “{choice.get('description') or choice.get('title')}”"
        else:
            # The picker's grid exposes no element to Accessibility (its 1,584 cells: no role, name or action;
            # b16-b17.md entry D6), so the row types the emoji in its search field and confirms it (AXConfirm, what
            # Return does there). Pressing the grid's cell waits for that fix.
            app.ax("action", "role=AXTextField;label=Search all emoji", "AXConfirm", check=False)
            how = "AXConfirm in the picker's search field (its grid has no Accessibility elements)"
        event = wait_new(t, bob, room, alice.user_id, known, f"the reaction after {how}")
        relation = event.get("content", {}).get("m.relates_to", {})
        opened = bob1.wait_decrypt(t, room, event, "the reaction: nio decrypts it") \
            if event["type"] == "m.room.encrypted" else {}
        return f"{how}: {event['event_id']} is {event['type']}, clear m.relates_to {json.dumps(relation, ensure_ascii=False)}" \
               f", decrypting to {opened.get('type')}"
    def reaction() -> str:
        try:
            return react()
        except Fail as failure:
            if "its grid has no Accessibility elements" in str(failure):
                raise Pending("the emoji picker's cells have no Accessibility elements and AXConfirm in its search "
                              "field chooses nothing (messages.md entry 5, b16-b17.md D6); waits for branch "
                              "ax-press-gaps") from None
            raise
    parts.run("reaction", reaction)

    def delete() -> str:
        doomed = f"to be deleted {tag()}"
        typed.append(doomed)
        send(app, doomed)
        event = wait_new(t, bob, room, alice.user_id, known, "the message to delete")
        steps.wait_shows(t, app, doomed, timeout=30)
        perform(t, app, doomed, "Delete")
        t.wait("the delete confirmation", lambda: app.find(role="AXButton", exact="Delete"), 15)
        app.press("role=AXButton;exact=Delete")
        redaction = wait_new(t, bob, room, alice.user_id, known, "the redaction", kind="m.room.redaction")
        return f"deleted {event['event_id']} ({event['type']}) with {redaction['event_id']}, " \
               f"content {json.dumps(redaction.get('content'))}"
    parts.run("delete", delete)

    in_thread = f"in a thread {tag()}"

    def do_thread() -> None:
        perform(t, app, theirs, "Reply in Thread")
        composer = t.wait("the thread card's composer", lambda: in_card(app, "AXTextArea", lambda n: True), 15)
        app.set(f"path={composer['path']}", in_thread)
        button = t.wait("the thread card's Send button",
                        lambda: in_card(app, "AXButton", lambda n: n.get("description") == "Send"), 10)
        app.press(f"path={button['path']}")
    parts.run("thread reply", text_part("the thread reply", in_thread, do_thread))
    if app.find(role="AXButton", exact="Close Thread"):
        app.ax("press", "role=AXButton;exact=Close Thread", check=False)

    def attachment_case(item: str, path: Path, secret: bytes) -> Callable[[], str]:
        def body() -> str:
            typed.append(path.name)
            since = time.monotonic()
            how = attach(t, app, item, path)
            event = wait_new(t, bob, room, alice.user_id, known, f"the {item} attachment", timeout=120)
            opened = bob1.wait_decrypt(t, room, event, f"the {item} attachment: nio decrypts it")
            inner = opened.get("content") or {}
            info = inner.get("info") or {}
            file = inner.get("file")
            problems = []
            if not file or "url" in inner:
                problems.append(f"no `file` with its key, or a plain `url`: {json.dumps(inner)[:300]}")
            if "thumbnail_url" in info:
                problems.append(f"a plain thumbnail_url {info['thumbnail_url']}")
            uploads = [r["upload"] for r in proxy.requests if "upload" in r and r["at"] >= since]
            for upload in uploads:
                body_bytes = upload["body"]
                if upload["content_type"] not in ("application/octet-stream", ""):
                    problems.append(f"an upload declared Content-Type {upload['content_type']}")
                if upload["query"]:
                    problems.append(f"an upload named itself in its query: {upload['query']}")
                if secret in body_bytes or path.name.encode() in body_bytes or body_bytes.startswith(b"\x89PNG"):
                    problems.append(f"an upload of {len(body_bytes)} bytes holds the file's bytes, name or signature")
            served = []
            for label, encrypted in (("file", file), ("thumbnail", info.get("thumbnail_file"))):
                if not encrypted:
                    continue
                media, headers = fetch_media(alice, encrypted["url"])
                disposition = headers.get("content-disposition", "")
                if path.name in disposition or path.suffix.lstrip(".") in headers.get("content-type", ""):
                    problems.append(f"the server serves the {label} with Content-Type {headers.get('content-type')} "
                                    f"and Content-Disposition “{disposition}”")
                plain = decrypt_attachment(media, encrypted)  # nio checks the event's SHA-256 of the ciphertext
                if label == "file" and path.suffix == ".png":
                    if not plain.startswith((b"\x89PNG", b"\xff\xd8\xff", b"RIFF", b"\x00\x00\x00")):
                        problems.append(f"the picture decrypts to {len(plain)} bytes that are no picture")
                    elif plain != path.read_bytes():
                        served.append(f"the app re-encoded the picture ({path.stat().st_size} -> {len(plain)} bytes)")
                elif label == "file" and plain != path.read_bytes():
                    problems.append(f"the {label} does not decrypt with the event's key to the chosen bytes")
                served.append(f"{label} {len(media)} bytes as {headers.get('content-type')}"
                              + (f", “{disposition}”" if disposition else ""))
            if problems:
                raise Fail(f"{event['event_id']} ({event['type']}): " + "; ".join(problems))
            return f"{how}: {event['event_id']} is {event['type']} decrypting to {inner.get('msgtype')} " \
                   f"“{inner.get('body')}” (thumbnail: {'encrypted' if info.get('thumbnail_file') else 'none'}); " \
                   f"{len(uploads)} upload(s) through the proxy, each application/octet-stream with no name in the " \
                   f"query and no byte of the file; served: {'; '.join(served)}; nio's attachment cipher gives the " \
                   f"file back"
        return body
    parts.run("attachment (Files…)", attachment_case("Files…", attachment, marker.encode()))
    picture = png(attachment.parent / f"holiday-photo-{tag()}.png")
    parts.run("attachment (Photos…)", attachment_case("Photos…", picture, picture.read_bytes()[64:96]))

    def new_member() -> str:
        carol_peer = host.open(carol, device_name="carol's laptop")
        carol_peer.call("ext_ei_verify_identity", password=carol.password)
        bob1.call("invite", room=room, user_id=carol.user_id)
        carol_peer.call("join", room=room)
        t.wait("carol's join on the server", lambda: bob.membership(room, carol.user_id) == "join", 30)
        words = f"welcome carol {tag()}"
        result = text_part("the message after carol joined", words, lambda: send(app, words), peer=carol_peer)()
        return "carol (nio) joined, then at once: " + result
    parts.run("right after a new member joined", new_member)

    def new_device() -> str:
        bob2 = host.open(bob, device_name="bob's phone")
        bob1.call("ext_ei_verify_sign_device", device_id=bob2.device_id)
        words = f"hello new phone {tag()}"
        typed.append(words)
        send(app, words)
        event = wait_new(t, bob, room, alice.user_id, known, "the message after bob's new device")
        expect[event["event_id"]] = words
        opened = bob1.wait_decrypt(t, room, event, "bob's laptop decrypts it")
        try:
            phone = bob2.wait_decrypt(t, room, event, "bob's new phone decrypts it", timeout=30)
            on_phone = f"bob's new phone ({bob2.device_id}) decrypts it too ({phone.get('type')})"
        except Fail:
            on_phone = f"bob's new phone ({bob2.device_id}) cannot decrypt it (the app may not have seen the device " \
                       f"yet; not a clear-text question)"
        if words not in json.dumps(opened.get("content"), ensure_ascii=False):
            raise Fail(f"{event['event_id']} decrypts without “{words}”")
        return f"bob's phone (nio) signed in, then at once: {event['event_id']} is {event['type']}, bob's laptop " \
               f"decrypts “{words}”; {on_phone}"
    parts.run("right after a new device joined", new_device)

    def failed_share() -> str:
        bob3 = host.open(bob, device_name="bob's tablet")
        bob1.call("ext_ei_verify_sign_device", device_id=bob3.device_id)
        proxy.refuse_claims.add((bob.user_id, bob3.device_id))
        words = f"tablet has no keys {tag()}"
        typed.append(words)
        send(app, words)
        event = wait_new(t, bob, room, alice.user_id, known, "the message whose key the tablet cannot get", timeout=90)
        expect[event["event_id"]] = words
        opened = bob1.wait_decrypt(t, room, event, "bob's laptop decrypts it")
        if words not in json.dumps(opened.get("content"), ensure_ascii=False):
            raise Fail(f"{event['event_id']} decrypts without “{words}”")
        try:
            bob3.wait_decrypt(t, room, event, "the tablet", timeout=10)
            tablet = "the tablet decrypts it anyway (the app had an Olm session with it already)"
        except Fail:
            tablet = "the tablet cannot decrypt it, as expected"
        return f"the proxy left bob's tablet ({bob3.device_id}) out of {proxy.refused} /keys/claim answer(s); " \
               f"{event['event_id']} is {event['type']}, bob's laptop decrypts “{words}”; {tablet}"
    parts.run("key sharing to one device fails", failed_share)

    def unsigned_device() -> str:
        old = host.open(bob, device_name="bob's unsigned old phone")
        words = f"not for the unsigned phone {tag()}"
        typed.append(words)
        since = time.monotonic()
        send(app, words)
        event = wait_new(t, bob, room, alice.user_id, known, "the message after bob's unsigned device", timeout=90)
        expect[event["event_id"]] = words
        opened = bob1.wait_decrypt(t, room, event, "bob's laptop decrypts it")
        if words not in json.dumps(opened.get("content"), ensure_ascii=False):
            raise Fail(f"{event['event_id']} decrypts without “{words}”")
        shares = [r["to_device"] for r in proxy.requests if "to_device" in r and r["at"] >= since]
        to_old = [s["type"] for s in shares if f"{bob.user_id}/{old.device_id}" in s["to"]]
        try:
            old.wait_decrypt(t, room, event, "the unsigned phone", timeout=15)
            raise Fail(f"bob's unsigned phone ({old.device_id}) decrypts {event['event_id']}: the key went to a device "
                       f"its owner never signed")
        except Fail as failure:
            if "decrypts " in str(failure) and "unsigned phone (" in str(failure):
                raise
        row_label = next((n.get("description", "") for n in app.tree()
                          if n["role"] == "AXCell" and words in n.get("description", "")), "")
        return f"bob's unsigned phone ({old.device_id}) cannot decrypt {event['event_id']} (to-device sends naming it: " \
               f"{to_old or 'none'}), bob's laptop can; the sender's row reads “{row_label}”, saying nothing about " \
               f"the device left out (the gap d6.md gave the encryption fixer)"
    parts.run("a device its owner never signed gets no key", unsigned_device)

    def offline() -> str:
        words = f"written offline {tag()}"
        typed.append(words)
        proxy.down = True
        cut = time.monotonic()
        send(app, words)
        t.wait("the app to try the server while it is unreachable", lambda: proxy.dropped > 0, 30)
        time.sleep(5)  # the app keeps retrying against a dead server for a while; nothing must arrive
        arrived = [e for e in sent_by(bob, room, alice.user_id) if e["event_id"] not in known and "state_key" not in e]
        if arrived:
            raise Fail(f"an event reached the server while the proxy dropped every connection: {arrived}")
        proxy.down = False
        event = wait_new(t, bob, room, alice.user_id, known, "the message written offline", timeout=180)
        expect[event["event_id"]] = words
        opened = bob1.wait_decrypt(t, room, event, "nio decrypts the offline message")
        if words not in json.dumps(opened.get("content"), ensure_ascii=False):
            raise Fail(f"{event['event_id']} decrypts without “{words}”")
        return f"the proxy dropped {proxy.dropped} connections for {time.monotonic() - cut:.0f} s; once it passed " \
               f"requests again {event['event_id']} arrived as {event['type']} and decrypts to “{words}”"
    parts.run("sent while the server is unreachable", offline)

    def just_joined() -> str:
        other = f"Just joined {tag()}"
        proxy.strip_all_invites = True  # before the room exists: the app's long poll answers the invitation at once
        second = bob1.call("create_room", name=other, invite=[alice.user_id], encrypted=True)["room_id"]
        rooms[second] = other
        proxy.strip_invite.add(second)
        proxy.strip_all_invites = False
        proxy.hold_after_join = second
        words = f"first words in a new room {tag()}"
        typed.append(words)
        accept(t, app, other)
        t.wait("alice's join of the second room", lambda: bob.membership(second, alice.user_id) == "join", 30)
        held = not proxy.sync_open.is_set()
        note = f"the invitation came without m.room.encryption ({proxy.stripped} stripped); the proxy held /sync " \
               f"from the moment the join was answered ({held})"
        try:
            app.wait_for(f"the composer of “{other}” while /sync is held", 20, role="AXTextArea", label="Message")
            since = time.monotonic()
            send(app, words)
            t.wait("the app to send in the new room while /sync is held", lambda: proxy.sends(second, since), 30)
            attempts = proxy.sends(second, since)
            note += f"; the composer was there and the app sent {len(attempts)} event(s) before the room's state " \
                    f"came by /sync: {[a['send']['type'] for a in attempts]}"
        except Fail as failure:
            note += f"; the app did not send before the room's state came by /sync ({str(failure)[:100]})"
            proxy.release_sync()
            app.wait_for(f"the composer of “{other}”", 60, role="AXTextArea", label="Message")
            send(app, words)
        proxy.release_sync()
        proxy.hold_after_join = None
        event = wait_new(t, bob, second, alice.user_id, set(), "the first message in the new room", timeout=90)
        known.add(event["event_id"])
        expect[event["event_id"]] = words
        opened = bob1.wait_decrypt(t, second, event, "nio decrypts the first message in the new room")
        if words not in json.dumps(opened.get("content"), ensure_ascii=False):
            raise Fail(f"{event['event_id']} decrypts without “{words}”")
        return f"{note}; on the server {event['event_id']} is {event['type']} and decrypts to “{words}”"
    parts.run("encryption state not yet loaded for a room just joined", just_joined)
    proxy.release_sync()
    proxy.hold_after_join = None

    def after_launch() -> Tuple[kit.App, str]:
        sheet = next((n for n in app.tree() if n["role"] == "AXSheet"), None)
        if sheet:
            words = [n.get("value") or n.get("title") for n in app.tree() if n["path"].startswith(sheet["path"] + "/")
                     and (n.get("value") or n.get("title"))]
            t.note(f"before Quit a sheet showed “{' '.join(words)}”; pressed its OK")
            app.ax("press", f"path={sheet['path']}/1", check=False)
        app.quit()
        proxy.hold_sync()
        words = f"before the first sync {tag()}"
        typed.append(words)
        again = t.launch(agent=True, extra_env=t.choose_files())
        parts.app = again
        # The cases after this one drive the relaunched app even when this case fails, never the one it quit.
        launched["app"] = again
        open_room(t, again, name)
        since = time.monotonic()
        send(again, words)
        try:
            t.wait("the app to send while its first /sync is held", lambda: proxy.sends(room, since), 45)
            before = "the app sent it while its first /sync was still held"
        except Fail:
            before = "the app waited for its first /sync before sending"
        proxy.release_sync()
        event = wait_new(t, bob, room, alice.user_id, known, "the message sent right after launch", timeout=120)
        expect[event["event_id"]] = words
        opened = bob1.wait_decrypt(t, room, event, "nio decrypts the message sent right after launch")
        if words not in json.dumps(opened.get("content"), ensure_ascii=False):
            raise Fail(f"{event['event_id']} decrypts without “{words}”")
        return again, f"relaunched with /sync held at the proxy; {before}; {event['event_id']} is {event['type']} " \
                      f"and decrypts to “{words}”"

    launched: Dict[str, kit.App] = {}

    def run_after_launch() -> str:
        again, evidence = after_launch()
        launched["app"] = again
        return evidence
    parts.run("right after launch, before the first sync", run_after_launch)
    proxy.release_sync()
    current = launched.get("app") or app

    def agent_read_only() -> str:
        if not current.alive():
            raise Fail("no running app to approve the agent client in")
        t.wait("the agent job with its .mcp service", lambda: mcp_client.agent_service(t)["has_service"], 90)
        client = mcp_client.connect(t, current, label="d8-read-only")
        handshake = client.initialize()
        approval = mcp_client.approve(t, current, client, scope="Read Only")
        read = client.call("read_messages", {"conversation": room})
        shown = json.dumps(read.get("structured") or read.get("content"), ensure_ascii=False)
        since = time.monotonic()
        before = {e["event_id"] for e in sent_by(bob, room, alice.user_id)}
        words = f"agent wants to say {tag()}"
        typed.append(words)
        refused = client.call("send_message", {"conversation": room, "markdown": words})
        if not refused.get("is_error"):
            raise Fail(f"a Read Only client's send_message was not refused: {json.dumps(refused)[:300]}")
        quiet(t, 30, "after the refused send_message the app sent", lambda: [
            r["send"]["type"] for r in proxy.sends(room, since)] + [
            e["event_id"] for e in sent_by(bob, room, alice.user_id) if e["event_id"] not in before])
        return f"MCP {handshake.get('protocol_version')} through the copy's fabric-mcp, approved Read Only " \
               f"(request {approval['code']}); read_messages answered is_error={read.get('is_error')} and " \
               f"{'shows' if first in shown else 'does not show'} the first message; send_message was refused " \
               f"(“{json.dumps(refused.get('structured') or refused.get('content'))[:120]}”), and in the 30 s after " \
               f"it the app sent nothing to the room through the proxy and the server holds no new event of alice's"
    parts.run("through the agent access server, Read Only", agent_read_only)

    def agent_send() -> str:
        if not current.alive():
            raise Fail("no running app to raise the agent client's scope in")
        mcp_client.set_scope(t, current, "Read and Send", status="Can read")
        client = mcp_client.connect(t, current, label="d8-read-and-send")
        client.initialize()
        known = {e["event_id"] for e in sent_by(bob, room, alice.user_id)}
        words = f"agent says {tag()}"
        typed.append(words)
        answer = client.call("send_message", {"conversation": room, "markdown": words})
        if answer.get("is_error"):
            raise Fail(f"a Read and Send client's send_message was refused: {json.dumps(answer)[:300]}")
        event = wait_new(t, bob, room, alice.user_id, known, "the agent's message")
        if event.get("type") != "m.room.encrypted":
            raise Fail(f"the agent's message reached the server as {event.get('type')}, not m.room.encrypted")
        opened = bob1.wait_decrypt(t, room, event, "the agent's message")
        return (f"raised to Read and Send in Settings › Agents (the in-app Access menu step); send_message answered "
                f"{json.dumps(answer.get('structured'))[:120]}; the server holds it as {event['event_id'][:12]} "
                f"m.room.encrypted, which bob's own device decrypts to "
                f"{'the words sent' if words in json.dumps(opened, ensure_ascii=False) else json.dumps(opened)[:120]}")
    parts.run("a send through the agent access server, Read and Send", agent_send)

    proxy.dump(t.folder / "proxy.jsonl")
    shares = [r["to_device"] for r in proxy.requests if "to_device" in r]
    t.note(f"the app's to-device sends through the proxy: {[(s['type'], len(s['to'])) for s in shares]}")
    # The verdict: every event alice sent, classified.
    lines, bad = [], []
    for target, label in rooms.items():
        mine = sent_by(bob, target, alice.user_id)
        encrypted = [e for e in mine if e.get("type") == "m.room.encrypted"]
        opened = bob1.decrypt(target, encrypted) if encrypted else {}
        for event in mine:
            what, problem = classify(event, opened.get(event["event_id"], {}))
            lines.append(f"{event['event_id'][:12]} {what}")
            if problem:
                bad.append(problem)
            whole = json.dumps(event, ensure_ascii=False)
            leaked = [w for w in typed + [marker] if w in whole]
            if leaked:
                bad.append(f"{event['event_id']} ({event.get('type')}) holds typed text in clear: {leaked}")
        t.note(f"alice's {len(mine)} events in “{label}” on the server: " + "; ".join(lines))
        lines = []
    wire = [r for r in proxy.requests if "send" in r]
    clear_wire = [f"{r['send']['type']} to {r['send']['room']} ({r['status']})" for r in wire
                  if r["send"]["type"] != "m.room.encrypted"]
    if clear_wire:
        bad.append(f"the app sent clear events through the proxy: {clear_wire}")
    for request in proxy.requests:
        blob = (request.get("send") or request.get("redact") or {}).get("raw") or request.get("raw") or b""
        upload = request.get("upload")
        if upload:
            blob = upload["body"] + json.dumps(upload["query"]).encode()
        found = [w for w in typed + [marker] if w.encode() in blob]
        if found:
            bad.append(f"{request['method']} {request['path']} carried typed text in clear: {found}")
    uploads = [r["upload"] for r in proxy.requests if "upload" in r]
    t.note(f"through the proxy the app sent {len(wire)} room events ({sorted({r['send']['type'] for r in wire})}), "
           f"{sum(1 for r in proxy.requests if 'redact' in r)} redaction(s) and {len(uploads)} upload(s) "
           f"({[(u['content_type'], u['query']) for u in uploads]})")
    pids = [a.pid for a in t.apps] + ([t.agent_pid()] if t.agent_pid() else [])
    entries = t.log(" OR ".join(f"processID == {pid}" for pid in pids))
    names = [w for w in typed if w.endswith((".txt", ".png"))]
    secret = [w for w in typed if w not in names] + [marker, alice.password]
    logged = [e for e in entries if any(w in e.get("eventMessage", "") for w in secret)]
    named = [e for e in entries if any(w in e.get("eventMessage", "") for w in names) and e not in logged]
    with open(t.folder / "log-matches.txt", "w") as out:
        for e in logged + named:
            out.write(json.dumps({k: e.get(k) for k in ("timestamp", "processID", "subsystem", "category",
                                                         "senderImagePath", "messageType", "eventMessage")}) + "\n")
    if logged:
        bad.append(f"the unified log holds typed message text or the password ({len(logged)} entries, "
                   f"log-matches.txt): " + "; ".join(f"[{e.get('subsystem')}/{e.get('category')}] "
                                                    f"{e.get('eventMessage', '')[:100]}" for e in logged[:3]))
    if named:
        t.note(f"FINDING: {len(named)} unified log entries name a chosen file (log-matches.txt), e.g. "
               f"{(named[0].get('senderImagePath') or '').rsplit('/', 1)[-1]} [{named[0].get('subsystem')}] "
               f"“{named[0].get('eventMessage', '')[:200]}”")
    worth = [e for e in entries if e.get("category") in ("crypto", "send", "sync") or e.get("messageType") in ("Error", "Fault")]
    with open(t.folder / "app-log.txt", "w") as out:
        for e in worth:
            if not any(w in e.get("eventMessage", "") for w in typed + [marker, alice.password]):
                out.write(f"{e.get('timestamp')} {e.get('processID')} [{e.get('category')}] {e.get('messageType')} "
                          f"{e.get('eventMessage', '')[:400]}\n")
    t.note(f"the unified log of the app and agent ({len(entries)} entries since the row began) holds no typed message "
           f"text, file text or password" if not logged else "the unified log LEAKS (see the failure)")
    if bad:
        parts.failed.insert(0, "CLEAR TEXT: " + " | ".join(bad))
    t.note(f"cases that ran and held ({len(parts.held)}): {', '.join(parts.held)}")
    if parts.failed or parts.pending:
        waiting = [p.split(":")[0] for p in parts.pending]
        raise Fail((f"{len(parts.failed)} problem(s): " + " || ".join(parts.failed) + "; " if parts.failed else
                    "no event alice sent is in clear; ")
                   + f"{len(parts.held)} case(s) ran and held ({', '.join(parts.held)}); "
                   + f"{len(waiting)} case(s) wait ({', '.join(waiting)}): " + " || ".join(parts.pending))
    t.note("no event alice sent to an encrypted room is in clear, and bob's nio decrypts every encrypted one")


def decrypt_attachment(media: bytes, file: Dict[str, Any]) -> bytes:
    """The spec's attachment cipher (AES-256-CTR with the JWK key and the IV, SHA-256 of the ciphertext), done by
    nio's own `decrypt_attachment` in the tools' environment."""
    script = ("import sys, json, nio.crypto.attachments as a;"
              "d=json.load(sys.stdin);"
              "sys.stdout.buffer.write(a.decrypt_attachment(bytes.fromhex(d['c']), d['k'], d['h'], d['iv']))")
    payload = json.dumps({"c": media.hex(), "k": file["key"]["k"], "h": file["hashes"]["sha256"], "iv": file["iv"]})
    result = subprocess.run([str(NIO_PYTHON), "-I", "-c", script], input=payload.encode(), capture_output=True,
                            timeout=60)
    if result.returncode != 0:
        raise Fail(f"nio's decrypt_attachment refused the upload: {result.stderr.decode()[-300:]}")
    return result.stdout
