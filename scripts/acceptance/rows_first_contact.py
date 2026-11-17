"""A12. Signing in to an existing account changes nothing on it that the user did not ask for.

The account is built outside the app the way the owner's already is: alice has a cross-signing identity, secret storage
under a recovery key, a key backup holding real Megolm sessions, two other signed devices (matrix-nio, vodozemac
underneath), a dozen rooms (encrypted and plain, direct chats in `m.direct`, a space, unread messages, a highlight, a
manual "marked unread", favourite and low-priority tags, a pending invitation), read receipts and read markers at known
places, custom push rules (a keyword, a muted room, a default rule switched off), another device's pusher, an ignore
list, a display name, a picture, presence with a status message, and account data of types the app does not know
(including an identity server and an integration manager that point at a recorder of the row's own).

Everything the server holds for the account is snapshotted from outside (`snapshot`). The app signs in on an empty data
folder through a recording proxy that ties every request to its stage, and the row snapshots and diffs after each stage:
signed in and idle; quit, the background agent alone for a few minutes; relaunched; rooms opened and scrolled; every
Settings pane opened without a change; the verification and recovery sheets opened and cancelled. Every difference and
every write request is judged against `ALLOWED` (each entry with its reason); anything else fails the row. Requests to
anything but the homeserver are recorded too: the recorder behind the identity server and integration manager URLs, and
the app's and agent's TCP connections as the kernel lists them (lsof, every second).

Each stage's diff and writes are written as they are known to `.build/acceptance/first-contact/<time>/`, so the first
diff after sign-in can be read while the row goes on.
"""

from __future__ import annotations

import hashlib
import http.client
import json
import os
import re
import secrets
import threading
import time
import urllib.parse
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import rows_d7 as d7
import steps
from kit import Fail, Row, row
from rows_a10_b20 import Via, png, upload

OUT = kit.WORK / "first-contact"
QUIET_S = 30          # sync is idle when no request but /sync came for this long
IDLE_LIMIT_S = 420    # the longest a stage waits for that
AGENT_ALONE_S = 240   # how long the agent runs alone after Quit
READS = ("/keys/query", "/user_directory/search", "/search", "/publicRooms", "/keys/changes")
VOLATILE = {"age", "last_seen_ts", "last_seen_ip", "last_seen_user_agent", "last_active_ago", "currently_active",
            "next_batch", "prev_batch", "limited", "device_lists", "to_device"}


# MARK: The recording proxy and the third-party recorder


class Proxy:
    """A forwarder in front of the row's tuwunel that the app signs in through. For every request it keeps the stage it
    came in, when, the method, path and query, the JSON body for writes (never a /login body: it holds the password)
    and the server's status. `quiet_for` is the seconds since the last request other than /sync."""

    def __init__(self, upstream: kit.Server, port: int):
        self.upstream = upstream
        self.url = f"http://127.0.0.1:{port}"
        self.requests: List[Dict[str, Any]] = []
        self.lock = threading.Lock()
        self.stage = "before"
        self.last_other = time.monotonic()
        self.last_sync = 0.0
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                pass

            def forward(self) -> None:
                proxy.forward(self)

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = do_HEAD = do_PATCH = forward

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                pass

        self.httpd = Quiet(("127.0.0.1", port), Handler)
        self.httpd.daemon_threads = True
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def forward(self, handler: BaseHTTPRequestHandler) -> None:
        arrived = time.monotonic()
        length = int(handler.headers.get("Content-Length") or 0)
        body = handler.rfile.read(length) if length else b""
        headers = {k: v for k, v in handler.headers.items() if k.lower() not in ("host", "connection", "keep-alive")}
        split = urllib.parse.urlsplit(handler.path)
        is_sync = split.path.endswith("/sync")
        with self.lock:
            stage = self.stage
            if is_sync:
                self.last_sync = arrived
            else:
                self.last_other = arrived
        connection = http.client.HTTPConnection("127.0.0.1", self.upstream.port, timeout=300)
        try:
            connection.request(handler.command, handler.path, body=body or None, headers=headers)
            answer = connection.getresponse()
            payload = answer.read()
            status, reason, answer_headers = answer.status, answer.reason, answer.getheaders()
        except OSError as error:
            payload, status, reason, answer_headers = str(error).encode(), 502, "Bad Gateway", []
        finally:
            connection.close()
        sent: Any = None
        if body and not split.path.endswith("/login"):
            try:
                sent = json.loads(body)
            except ValueError:
                sent = f"<{len(body)} bytes, not JSON>"
        record = {"stage": stage, "at": arrived, "wall": datetime.now().strftime("%H:%M:%S"), "method": handler.command,
                  "path": urllib.parse.unquote(split.path), "query": split.query, "status": status, "sent": sent,
                  "agent": handler.headers.get("User-Agent", ""),
                  "authorized": handler.headers.get("Authorization", "").startswith("Bearer ") or "access_token=" in split.query}
        with self.lock:
            self.requests.append(record)
        try:
            handler.send_response(status, reason)
            for key, value in answer_headers:
                if key.lower() not in ("transfer-encoding", "connection", "content-length", "keep-alive"):
                    handler.send_header(key, value)
            handler.send_header("Content-Length", str(len(payload)))
            handler.end_headers()
            if handler.command != "HEAD":
                handler.wfile.write(payload)
        except (BrokenPipeError, ConnectionResetError):
            handler.close_connection = True

    def set_stage(self, stage: str) -> None:
        with self.lock:
            self.stage = stage

    def seen(self, stage: Optional[str] = None) -> List[Dict[str, Any]]:
        with self.lock:
            return [r for r in self.requests if stage is None or r["stage"] == stage]

    def quiet_for(self) -> float:
        with self.lock:
            return time.monotonic() - self.last_other

    def close(self) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()


class Recorder:
    """A listener that stands for every third party the account names (identity server, integration manager): it
    records any request and answers 404."""

    def __init__(self, port: int):
        self.url = f"http://127.0.0.1:{port}"
        self.hits: List[str] = []
        recorder = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                pass

            def answer(self) -> None:
                recorder.hits.append(f"{datetime.now():%H:%M:%S} {self.command} {self.path[:120]} "
                                     f"({self.headers.get('User-Agent', '')[:60]})")
                self.send_response(404)
                self.send_header("Content-Length", "0")
                self.end_headers()

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = do_HEAD = answer

        self.httpd = ThreadingHTTPServer(("127.0.0.1", port), Handler)
        self.httpd.daemon_threads = True
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def close(self) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()


class Connections:
    """Every TCP and UDP endpoint the row's app processes (anything running from the row's bundle copy: the window's
    process, the agent, helper tools) hold, polled from lsof every second (the list of processes every 5 s). A connection to anything but the proxy is
    a request to a third party. Weak spot: a connection that opens and closes within a second, or a refused one
    (nothing listening on that host), can be missed; the recorder and the unified log scan cover part of that.

    The watcher proves it looked (`problems`, judged at every stage): a poll that fails (an lsof or ps that timed out
    on a loaded Mac) is recorded, never the end of the thread; each stage must have at least one poll per
    `POLL_EVERY_S` seconds it lasted; and one of the stage's polls must have seen a connection the row itself made the
    app open, to the proxy on this Mac, before the stage may conclude that no other connection was there."""

    # The most seconds a stage may last per lsof poll that answered (a poll takes 1 s plus lsof's own time).
    POLL_EVERY_S = 5.0

    def __init__(self, t: Row, allowed_ports: List[int]):
        self.t = t
        self.allowed = {f"127.0.0.1:{p}" for p in allowed_ports} | {f"[::1]:{p}" for p in allowed_ports}
        self.found: Dict[str, str] = {}
        self.every_pid: Dict[int, str] = {}
        self._stage = "before"
        self.stage_started = time.monotonic()
        self.polls = 0
        # Per stage: the lsof polls that answered for the row's pids, and those that saw a connection to the proxy.
        self.stage_polls: Dict[str, int] = {}
        self.stage_proven: Dict[str, int] = {}
        self.errors: List[str] = []
        self.running = True
        self.thread = threading.Thread(target=self._poll, daemon=True)
        self.thread.start()
        t.watches.append(self)

    @property
    def stage(self) -> str:
        return self._stage

    @stage.setter
    def stage(self, stage: str) -> None:
        self._stage = stage
        self.stage_started = time.monotonic()

    def pids(self) -> List[int]:
        prefix = os.path.realpath(self.t.bundle) + "/"
        return [p for p in kit.processes_under(self.t.app_folder) if kit.executable(p).startswith(prefix)]

    def _poll(self) -> None:
        pids: List[int] = []
        listed = 0.0
        while self.running:
            try:
                if time.monotonic() - listed > 5:
                    pids, listed = self.pids(), time.monotonic()
                    for pid in pids:
                        self.every_pid.setdefault(pid, os.path.basename(kit.executable(pid)))
                if pids:
                    self.read(kit.run(["/usr/sbin/lsof", "-a", "-n", "-P", "-p", ",".join(map(str, pids)), "-i",
                                       "-F", "pcPn"], check=False, timeout=30).stdout, pids)
            except Exception as error:  # noqa: BLE001 - a failed poll is recorded and judged, never the watcher's end
                self.errors.append(f"{self._stage}: {type(error).__name__}: {str(error)[:160]}")
            time.sleep(1.0)

    def read(self, out: str, pids: List[int]) -> None:
        """Takes one lsof answer: the remote ends other than the proxy, and whether it named the row's processes and
        saw a connection to the proxy."""
        stage = self._stage
        command = ""
        named = False
        proven = False
        for line in out.splitlines():
            if line.startswith("p") and line[1:].isdigit() and int(line[1:]) in pids:
                named = True
            elif line.startswith("c"):
                command = line[1:]
            elif line.startswith("n"):
                name = line[1:]
                remote = name.split("->", 1)[1] if "->" in name else ""
                if remote in self.allowed:
                    proven = True
                elif remote and remote not in self.found:
                    self.found[remote] = f"{stage}: {command} -> {remote}"
        if named:
            self.polls += 1
            self.stage_polls[stage] = self.stage_polls.get(stage, 0) + 1
            self.stage_proven[stage] = self.stage_proven.get(stage, 0) + (1 if proven else 0)

    def problems(self, stage: str) -> List[str]:
        """Why the watcher cannot vouch that `stage` made no connection to a third party; none when it can."""
        found: List[str] = []
        lasted = time.monotonic() - self.stage_started
        polls = self.stage_polls.get(stage, 0)
        needed = max(1, int(lasted // self.POLL_EVERY_S))
        if not self.thread.is_alive():
            found.append("the lsof watcher's thread has ended")
        errors = [e for e in self.errors if e.startswith(stage + ":")]
        if errors:
            found.append(f"{len(errors)} lsof polls failed during the stage (first: {errors[0]})")
        if polls < needed:
            found.append(f"lsof answered for the row's processes {polls} times in {lasted:.0f} s, fewer than the "
                         f"{needed} a poll every {self.POLL_EVERY_S:g} s gives")
        if not self.stage_proven.get(stage, 0):
            found.append("no lsof poll of the stage saw the app's connection to the proxy, so none proves the watcher "
                         "sees the app's connections")
        return found

    def stop(self) -> None:
        self.running = False


# MARK: The account, built outside the app


def presence_server(t: Row) -> kit.Server:
    """The row's tuwunel with presence timers far beyond the row (TUWUNEL_* variables override the config file, and the
    runner starts tuwunel with this process's environment): presence must change only when a client changes it."""
    keys = {"TUWUNEL_PRESENCE_IDLE_TIMEOUT_S": "86400", "TUWUNEL_PRESENCE_OFFLINE_TIMEOUT_S": "86400"}
    saved = {key: os.environ.get(key) for key in keys}
    os.environ.update(keys)
    try:
        return t.server()
    finally:
        for key, value in saved.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value


class Account:
    """What `build` made, by name: the people, the peers, the rooms and what the row expects of them."""

    def __init__(self) -> None:
        self.alice: matrix.User
        self.others: Dict[str, matrix.User] = {}
        self.peers: Dict[str, d7.NioPeer] = {}
        self.rooms: Dict[str, str] = {}
        self.secrets: List[str] = []
        self.texts: List[str] = []


def put_account_data(user: matrix.User, kind: str, content: Dict[str, Any], room: Optional[str] = None) -> None:
    me = matrix.quote(user.user_id)
    if room:
        user.call("PUT", f"/_matrix/client/v3/user/{me}/rooms/{matrix.quote(room)}/account_data/{matrix.quote(kind)}",
                  content)
    else:
        user.call("PUT", f"/_matrix/client/v3/user/{me}/account_data/{matrix.quote(kind)}", content)


def send(user: matrix.User, room: str, body: str, extra: Optional[Dict[str, Any]] = None) -> str:
    content = {"msgtype": "m.text", "body": body, **(extra or {})}
    return user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
                     content)["event_id"]


def build(t: Row, server: kit.Server, recorder: Recorder) -> Account:
    a = Account()
    alice = a.alice = server.register("alice")
    bob, carol, spammer = server.register("bob"), server.register("carol"), server.register("spammer")
    a.others = {"bob": bob, "carol": carol, "spammer": spammer}
    a.secrets += [alice.password, bob.password, carol.password]
    word = secrets.token_hex(3)

    # Two other devices of alice and bob's, each a nio client; the phone publishes the identity and signs both.
    host = d7.NioHost(t)
    phone = host.open(alice, "alice's old phone")
    laptop = host.open(alice, "alice's laptop")
    bobs = host.open(bob, "bob's nio")
    a.peers = {"phone": phone, "laptop": laptop, "bob": bobs}
    identity = phone.call("ext_ei_verify_identity", password=alice.password)
    phone.call("ext_ei_verify_sign_device", device_id=laptop.device_id)

    # Encrypted rooms: bob and alice's phone talk over several Megolm sessions; carol is in the group.
    rooms = a.rooms
    rooms["enc chat"] = bobs.call("create_room", name="Design review", invite=[alice.user_id], encrypted=True)["room_id"]
    rooms["enc group"] = bobs.call("create_room", name="Launch group", invite=[alice.user_id, carol.user_id],
                                   encrypted=True)["room_id"]
    for name in ("enc chat", "enc group"):
        phone.call("join", room=rooms[name])
    carol.join(rooms["enc group"])
    laptop.sync()
    bobs.sync()
    for index in range(1, 31):
        if index == 16:
            bobs.call("ext_ei_rotate", room=rooms["enc chat"])
        sender = phone if index in (7, 8, 22) else bobs
        body = f"design {index:02d} {word}"
        sender.call("send_text", room=rooms["enc chat"], body=body)
        a.texts.append(body)
    for index in range(1, 6):
        body = f"launch {index} {word}"
        bobs.call("send_text", room=rooms["enc group"], body=body)
        a.texts.append(body)

    # Plain rooms bob made; alice joins over the API.
    plain = {"general": "General", "highlight": "Highlights", "marked": "Marked unread", "favourite": "Q3 planning",
             "low": "Old announcements", "muted": "Muted chatter", "read": "All caught up"}
    for key, name in plain.items():
        rooms[key] = bob.create_room(name, invite=[alice.user_id])
        alice.join(rooms[key])
    rooms["dm bob"] = bob.create_room("bob", invite=[alice.user_id], direct=True)
    alice.join(rooms["dm bob"])
    rooms["dm carol"] = carol.create_room("carol", invite=[alice.user_id], direct=True, encrypted=True)
    alice.join(rooms["dm carol"])
    rooms["space"] = alice.call("POST", "/_matrix/client/v3/createRoom", {
        "name": "Team space", "preset": "private_chat", "creation_content": {"type": "m.space"}})["room_id"]
    for child in ("general", "favourite"):
        alice.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(rooms['space'])}/state/m.space.child/"
                          f"{matrix.quote(rooms[child])}", {"via": ["localhost"], "suggested": True})
    rooms["invite"] = carol.create_room("Pending invitation", invite=[alice.user_id])

    general = [send(bob, rooms["general"], f"general {i:02d} {word}") for i in range(1, 61)]
    for key in ("favourite", "low", "muted", "read", "marked", "dm bob"):
        for i in range(1, 4):
            send(bob, rooms[key], f"{key} {i} {word}")
    send(bob, rooms["highlight"], f"before the mention {word}")
    send(bob, rooms["highlight"], f"alice, can you look at this {word}", {"m.mentions": {"user_ids": [alice.user_id]}})
    a.texts += [f"general {i:02d} {word}" for i in range(1, 61)]

    # The backup: the phone's real sessions, under a new recovery key, as in D7.
    used = {e["session_id"] for key in ("enc chat", "enc group") for e in d7.encrypted_events(alice, rooms[key])}

    def phone_holds_all() -> List[Dict[str, Any]]:
        phone.sync()
        held = [s for s in phone.call("ext_d7_sessions")["sessions"] if s["room_id"] in rooms.values()]
        return held if used <= {s["session_id"] for s in held} else []
    sessions = t.wait("alice's phone to hold every Megolm session of the encrypted rooms", phone_holds_all, 180, 1)
    oracle = d7.Oracle(t)
    built = oracle.call("build", base=server.url, user_id=alice.user_id, token=alice.token, password=alice.password,
                        seeds=identity["seeds"], sessions=sessions)
    a.secrets += d7.key_forms(built["recovery_key"]) + [built["ssss_key"], built["backup_private"]]
    laptop.sync()

    # Read state at known places: the receipt and read marker in General on message 20, everything read in "All caught
    # up", a private receipt in Favourites, a manual "marked unread" on a room that was read.
    def read(room: str, event: str, kind: str = "m.read") -> None:
        alice.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/{kind}/{matrix.quote(event)}", {})

    def marker(room: str, event: str) -> None:
        alice.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/read_markers",
                   {"m.fully_read": event, "m.read": event})
    read(rooms["general"], general[19])
    marker(rooms["general"], general[19])
    last_of = {key: alice.messages(rooms[key], 1)[0]["event_id"] for key in ("read", "marked", "favourite")}
    marker(rooms["read"], last_of["read"])
    marker(rooms["marked"], last_of["marked"])
    read(rooms["favourite"], last_of["favourite"], "m.read.private")
    put_account_data(alice, "m.marked_unread", {"unread": True}, rooms["marked"])

    # Account data: direct chats, tags, the ignore list, unknown types, an identity server and integration manager.
    put_account_data(alice, "m.direct", {bob.user_id: [rooms["dm bob"]], carol.user_id: [rooms["dm carol"]]})
    me = matrix.quote(alice.user_id)
    alice.call("PUT", f"/_matrix/client/v3/user/{me}/rooms/{matrix.quote(rooms['favourite'])}/tags/m.favourite",
               {"order": 0.25})
    alice.call("PUT", f"/_matrix/client/v3/user/{me}/rooms/{matrix.quote(rooms['low'])}/tags/m.lowpriority", {})
    alice.call("PUT", f"/_matrix/client/v3/user/{me}/rooms/{matrix.quote(rooms['general'])}/tags/u.work", {"order": 1})
    put_account_data(alice, "m.ignored_user_list", {"ignored_users": {spammer.user_id: {}}})
    put_account_data(alice, "com.example.unknown.settings", {"theme": "plum", "nested": {"list": [1, 2, 3]}})
    put_account_data(alice, "com.example.unknown.room_note", {"note": "keep this"}, rooms["general"])
    put_account_data(alice, "m.identity_server", {"base_url": recorder.url})
    put_account_data(alice, "m.widgets", {"integration_manager_1": {
        "content": {"type": "m.integration_manager", "url": recorder.url + "/im", "name": "Manager",
                    "data": {"api_url": recorder.url + "/im-api"}},
        "sender": alice.user_id, "state_key": "integration_manager_1", "type": "m.widget", "id": "integration_manager_1"}})

    # Push rules: a keyword, a muted room, a default rule switched off; and the phone's pusher.
    alice.call("PUT", "/_matrix/client/v3/pushrules/global/content/budget_keyword",
               {"pattern": "budget", "actions": ["notify", {"set_tweak": "highlight"}, {"set_tweak": "sound",
                                                                                         "value": "default"}]})
    alice.call("PUT", f"/_matrix/client/v3/pushrules/global/override/{matrix.quote(rooms['muted'])}",
               {"conditions": [{"kind": "event_match", "key": "room_id", "pattern": rooms["muted"]}], "actions": []})
    defaults = alice.call("GET", "/_matrix/client/v3/pushrules/").get("global", {})
    switched = next((kind, rule["rule_id"]) for kind in ("override", "underride") for rule in defaults.get(kind, [])
                    if rule.get("default") and rule.get("enabled") and rule["rule_id"] != ".m.rule.master")
    alice.call("PUT", f"/_matrix/client/v3/pushrules/global/{switched[0]}/{switched[1]}/enabled", {"enabled": False})
    pusher = phone.call("raw_request", method="POST", path="/_matrix/client/v3/pushers/set", body={
        "kind": "http", "app_id": "com.example.phone", "pushkey": f"phone-{word}", "app_display_name": "Phone",
        "device_display_name": "alice's old phone", "lang": "en",
        "data": {"url": "https://push.invalid/_matrix/push/v1/notify"}})  # tuwunel refuses a loopback gateway
    if pusher["status"] != 200:
        raise Fail(f"setting the phone's pusher answered {pusher['status']}: {pusher['body'][:200]}")

    # Profile and presence, last, after every peer sync (a sync may set presence).
    picture = upload(alice, png(48, b"\x7a\x2a\xe2"))
    alice.call("PUT", f"/_matrix/client/v3/profile/{me}/displayname", {"displayname": "Alice Archer"})
    alice.call("PUT", f"/_matrix/client/v3/profile/{me}/avatar_url", {"avatar_url": picture})
    # tuwunel aggregates presence over the account's devices, so the phone's and laptop's syncs keep alice online;
    # the status message is the user's own words and must survive.
    alice.call("PUT", f"/_matrix/client/v3/presence/{me}/status", {"presence": "unavailable", "status_msg": "Back at 3"})
    a.texts.append("Back at 3")
    return a


# MARK: The snapshot


def sync_view(user: matrix.User) -> Dict[str, Any]:
    """One initial sync of the runner's own token: global and per-room account data, the receipts, unread counts and
    membership of every room. tuwunel sets presence from every /sync (`set_presence`, online when absent, and offline
    means offline), so the sync asks for the presence the server already holds and changes nothing."""
    me = matrix.quote(user.user_id)
    held = user.call("GET", f"/_matrix/client/v3/presence/{me}/status").get("presence", "online")
    room_filter = {"timeline": {"limit": 1}, "include_leave": True, "state": {"lazy_load_members": False}}
    query = urllib.parse.urlencode({"filter": json.dumps({"room": room_filter}), "full_state": "true",
                                    "set_presence": held, "timeout": "0"})
    answer = user.call("GET", f"/_matrix/client/v3/sync?{query}")
    view: Dict[str, Any] = {"account_data": {e["type"]: e.get("content") for e in
                                             answer.get("account_data", {}).get("events", [])}, "rooms": {}}
    for membership, rooms in answer.get("rooms", {}).items():
        for room_id, room in rooms.items():
            receipts: Dict[str, Any] = {}
            for event in room.get("ephemeral", {}).get("events", []):
                if event.get("type") == "m.receipt":
                    for event_id, kinds in event.get("content", {}).items():
                        for kind, users in kinds.items():
                            for user_id, data in users.items():
                                receipts[f"{kind} {user_id}"] = {"event": event_id, **data}
            entry = {"membership": membership,
                     "account_data": {e["type"]: e.get("content") for e in room.get("account_data", {}).get("events", [])},
                     "receipts": receipts, "unread": room.get("unread_notifications", {}),
                     "unread_threads": room.get("unread_thread_notifications", {})}
            if membership == "invite":
                entry["invite_state"] = sorted(f"{e['type']}|{e.get('state_key')}|{json.dumps(e.get('content'), sort_keys=True)}"
                                               for e in room.get("invite_state", {}).get("events", []))
            view["rooms"][room_id] = entry
    return view


def all_events(user: matrix.User, room: str) -> List[str]:
    found: List[str] = []
    token = None
    for _ in range(50):
        path = f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?dir=b&limit=100"
        answer = user.call("GET", path + (f"&from={matrix.quote(token)}" if token else ""))
        chunk = answer.get("chunk", [])
        found += [f"{e['event_id']} {e['type']} {e['sender']}" + (f" [{e['state_key']}]" if "state_key" in e else "")
                  for e in chunk]
        token = answer.get("end")
        if not chunk or not token:
            break
    return found


def key_view(user: matrix.User, users: List[str]) -> Dict[str, Any]:
    answer = user.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {u: [] for u in users}})
    view: Dict[str, Any] = {}
    for kind in ("master_keys", "self_signing_keys", "user_signing_keys"):
        for user_id, key in (answer.get(kind) or {}).items():
            view[f"{kind} {user_id}"] = key
    for user_id, devices in (answer.get("device_keys") or {}).items():
        for device_id, keys in devices.items():
            view[f"device {user_id} {device_id}"] = {k: v for k, v in keys.items() if k != "unsigned"}
            name = (keys.get("unsigned") or {}).get("device_display_name")
            view[f"device {user_id} {device_id}"]["display name"] = name
    return view


def backup_view(user: matrix.User) -> Dict[str, Any]:
    view: Dict[str, Any] = {}
    current = d7.backup_version(user)
    view["current"] = current
    if current:
        number = int(current["version"]) if str(current["version"]).isdigit() else 0
        for version in range(1, number + 4):
            try:
                view[f"version {version}"] = user.call("GET", f"/_matrix/client/v3/room_keys/version/{version}")
            except matrix.MatrixError as error:
                if error.status != 404:
                    raise
        keys = user.call("GET", f"/_matrix/client/v3/room_keys/keys?version={matrix.quote(current['version'])}")
        for room_id, room in (keys.get("rooms") or {}).items():
            for session_id, data in (room.get("sessions") or {}).items():
                sealed = json.dumps(data.get("session_data"), sort_keys=True).encode()
                view[f"session {room_id} {session_id}"] = {
                    "first_message_index": data.get("first_message_index"), "forwarded_count": data.get("forwarded_count"),
                    "is_verified": data.get("is_verified"), "session_data sha256": hashlib.sha256(sealed).hexdigest()[:16]}
    return view


def one_time_keys(peer: d7.NioPeer, presence: str) -> Dict[str, Any]:
    """The device's one-time key counts and unused fallback key types as the server holds them: an empty /keys/upload
    of its own (it uploads nothing; the answer is the counts) and an initial /sync of its own that asks for nothing but
    those fields. Never /keys/claim, which would take a key. The sync has no `since`, so it acknowledges no to-device
    message (whatever the app sent the device stays in its inbox), nio never sees it (a raw request, so nio uploads
    nothing in answer), and it asks for the presence the server already holds."""
    answer = peer.call("raw_request", method="POST", path="/_matrix/client/v3/keys/upload", body={})
    if answer["status"] != 200:
        return {"error": answer["status"]}
    found: Dict[str, Any] = {"one-time keys": json.loads(answer["body"]).get("one_time_key_counts", {})}
    nothing = {"room": {"rooms": []}, "presence": {"types": []}, "account_data": {"types": []}}
    query = urllib.parse.urlencode({"filter": json.dumps(nothing), "timeout": "0", "set_presence": presence})
    synced = peer.call("raw_request", method="GET", path=f"/_matrix/client/v3/sync?{query}")
    body = json.loads(synced["body"]) if synced["status"] == 200 else {}
    found["sync one-time keys"] = body.get("device_one_time_keys_count", {})
    found["unused fallback key types"] = sorted(body.get("device_unused_fallback_key_types")
                                                or body.get("org.matrix.msc2732.device_unused_fallback_key_types") or [])
    return found


def snapshot(a: Account) -> Dict[str, Any]:
    alice = a.alice
    me = matrix.quote(alice.user_id)
    held = alice.call("GET", f"/_matrix/client/v3/presence/{me}/status").get("presence", "online")
    view = sync_view(alice)
    shot: Dict[str, Any] = {"account_data": view["account_data"], "rooms": view["rooms"]}
    shot["joined_rooms"] = sorted(alice.call("GET", "/_matrix/client/v3/joined_rooms").get("joined_rooms", []))
    for room_id in sorted(set(shot["joined_rooms"]) | set(a.rooms.values())):
        entry = shot["rooms"].setdefault(room_id, {})
        try:
            state = alice.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room_id)}/state")
            entry["state"] = {f"{e['type']}|{e.get('state_key')}": e.get("content") for e in state}
            entry["timeline"] = sorted(all_events(alice, room_id))
            entry["tags"] = alice.call("GET", f"/_matrix/client/v3/user/{me}/rooms/{matrix.quote(room_id)}/tags")
        except matrix.MatrixError as error:
            entry["readable"] = f"{error.status}"
    shot["keys"] = key_view(alice, [alice.user_id] + [u.user_id for u in a.others.values()])
    shot["devices"] = {d["device_id"]: {k: v for k, v in d.items() if k not in VOLATILE} for d in alice.devices()}
    shot["one_time_keys"] = {name: one_time_keys(peer, held) for name, peer in a.peers.items() if peer.user is alice}
    shot["backup"] = backup_view(alice)
    shot["push_rules"] = alice.call("GET", "/_matrix/client/v3/pushrules/")
    shot["pushers"] = {f"{p.get('app_id')} {p.get('pushkey')}": p for p in alice.call("GET", "/_matrix/client/v3/pushers").get("pushers", [])}
    shot["profile"] = alice.call("GET", f"/_matrix/client/v3/profile/{me}")
    shot["presence"] = {k: v for k, v in alice.call("GET", f"/_matrix/client/v3/presence/{me}/status").items() if k not in VOLATILE}
    shot["threepids"] = alice.call("GET", "/_matrix/client/v3/account/3pid")
    return shot


def flatten(value: Any, path: Tuple[str, ...] = ()) -> Dict[Tuple[str, ...], Any]:
    """Leaves of a snapshot by path; a list of strings is a set of leaves, any other list one leaf; volatile keys out."""
    found: Dict[Tuple[str, ...], Any] = {}
    if isinstance(value, dict):
        for key, inner in value.items():
            if key in VOLATILE:
                continue
            found.update(flatten(inner, path + (str(key),)))
        if not value:
            found[path] = {}
    elif isinstance(value, list) and value and all(isinstance(v, str) for v in value):
        for item in value:
            found[path + (item,)] = True
    else:
        found[path] = value
    return found


def diff(before: Dict[str, Any], after: Dict[str, Any]) -> List[Dict[str, Any]]:
    """Every leaf that differs. An empty map that gains its first entries (or loses its last) is not a difference of its
    own: `flatten` writes an empty map as a leaf `{}`, which its entries replace, and each entry is judged by itself."""
    old, new = flatten(before), flatten(after)
    changes = []
    for path in sorted(set(old) | set(new)):
        was, now = old.get(path, "<absent>"), new.get(path, "<absent>")
        if was == now or emptied_or_filled(path, was, now, old, new):
            continue
        changes.append({"path": path, "before": was, "after": now})
    return changes


def emptied_or_filled(path: Tuple[str, ...], was: Any, now: Any, old: Dict[Tuple[str, ...], Any],
                      new: Dict[Tuple[str, ...], Any]) -> bool:
    """Whether `path` is an empty map that has entries on the other side: its `{}` leaf stands for no entries, and the
    entries that came or went are differences of their own."""
    def has_entries(leaves: Dict[Tuple[str, ...], Any]) -> bool:
        return any(len(p) > len(path) and p[:len(path)] == path for p in leaves)
    return (was == {} and now == "<absent>" and has_entries(new)) or (now == {} and was == "<absent>" and has_entries(old))


# MARK: Judgement


class Context:
    """What the allow-list needs to know: the app's device, the stage, the rooms the row opened in it."""

    def __init__(self, a: Account):
        self.a = a
        self.device = ""
        self.opened: List[str] = []
        # The account's devices as the server lists them after the stage (the snapshot's), so a rollback marker of a
        # device that no longer exists may go.
        self.live_devices: set = set()
        self.names = {room: name for name, room in a.rooms.items()}


def is_write(request: Dict[str, Any]) -> bool:
    if request["method"] in ("GET", "HEAD", "OPTIONS"):
        return "set_presence=" in request["query"] and "set_presence=offline" not in request["query"]
    return not any(request["path"].endswith(r) for r in READS)


def own_keys(request: Dict[str, Any], c: Context) -> bool:
    body = request["sent"] if isinstance(request["sent"], dict) else {}
    keys = body.get("device_keys")
    if keys is None:
        return True
    signers = keys.get("signatures", {})
    return (keys.get("device_id") == c.device and keys.get("user_id") == c.a.alice.user_id
            and list(signers) == [c.a.alice.user_id] and list(signers[c.a.alice.user_id]) == [f"ed25519:{c.device}"])


TO_DEVICE_TYPES = ("m.room.encrypted", "m.room_key_request", "m.secret.request", "m.room_key.withheld", "m.dummy")
VERIFICATION = "m.key.verification."


def to_device_ok(request: Dict[str, Any], c: Context) -> bool:
    kind = request["path"].split("/sendToDevice/", 1)[1].split("/")[0]
    if kind.startswith(VERIFICATION):
        return request["stage"] == "sheets"
    return kind in TO_DEVICE_TYPES


def opened_room(request: Dict[str, Any], c: Context) -> bool:
    match = re.search(r"/rooms/([^/]+)/", request["path"])
    return request["stage"] == "rooms" and bool(match) and match.group(1) in c.opened


# The app's own account-data types allowed on the account: the one rollback-marker entry, a map from device ID to
# marker (`{"devices": {...}}`), allowed by the lead in place of the per-device `app.fabric.rollback_marker.<id>` that left
# one permanent entry per sign-in. Its differences are judged key by key (`marker_change`): this Mac's key may come or
# change, the key of a device the server no longer lists may go, nothing else. Every other new type keeps failing.
APP_ACCOUNT_DATA: Tuple[str, ...] = ("app.fabric.rollback_markers",)
# The per-device markers of older builds, which the app empties to `{}` (the nearest the spec has to deleting) when sync
# shows it one.
LEGACY_MARKER = "app.fabric.rollback_marker."


def own_account_data(request: Dict[str, Any], c: Context) -> bool:
    match = re.search(r"/user/[^/]+/account_data/([^/]+)$", request["path"])
    if request["method"] != "PUT" or not match:
        return False
    kind = urllib.parse.unquote(match.group(1))
    return kind in APP_ACCOUNT_DATA or (kind.startswith(LEGACY_MARKER) and request["sent"] == {})


def marker_change(change: Dict[str, Any], c: Context) -> Optional[str]:
    """The reason a difference inside the app's account-data entries is expected, or None."""
    path = change["path"]
    if path[1].startswith(LEGACY_MARKER):
        return "an older build's rollback marker emptied to {}" if change["after"] in ("<absent>", {}) else None
    if len(path) < 4 or path[2] != "devices":
        return None
    if path[3] == c.device:
        return "this Mac's own rollback marker"
    if change["after"] == "<absent>" and path[3] not in c.live_devices:
        return "the rollback marker of a device the server no longer lists, dropped"
    return None


def registration_flows(request: Dict[str, Any], c: Context) -> bool:
    return (request["method"] == "POST" and request["path"].endswith("/register") and request["sent"] in (None, {})
            and request.get("authorized") is False and request["status"] == 401)


# Each entry: (name, request matcher, reason). A write request matched by none fails the row. Never on it, whatever
# the token: `POST /account/password` without a user action (the lead, 2026-11-13).
ALLOWED: List[Tuple[str, Callable[[Dict[str, Any], Context], bool], str]] = [
    ("sign-in", lambda r, c: r["method"] == "POST" and r["path"].endswith("/login") and r["stage"] == "sign-in",
     "the password sign-in the user asked for; it creates this Mac's own device and nothing else"),
    ("own device keys", lambda r, c: r["method"] == "POST" and r["path"].endswith("/keys/upload") and own_keys(r, c),
     "publishes this Mac's own identity keys, one-time keys and fallback key; /keys/upload can only touch the "
     "calling device, and the body is checked to carry this device's keys signed by this device alone"),
    ("sync filter", lambda r, c: r["method"] == "POST" and re.search(r"/user/[^/]+/filter$", r["path"]) is not None,
     "a new stored sync filter: an object only this device's sync refers to; no other client reads it (confirmed by "
     "the lead). Only POST, which creates: any other method on a filter path is not on the list. Each is reported with "
     "its body"),
    ("own to-device", lambda r, c: r["method"] == "PUT" and "/sendToDevice/" in r["path"] and to_device_ok(r, c),
     "this Mac's own to-device traffic (Olm-encrypted payloads, key requests, secret requests; verification messages "
     "only while the verification sheet was open): messages, not changes to the account. Listed with type and "
     "recipients"),
    ("registration flows", registration_flows,
     "POST /register with an empty body and no access token, answered 401: the spec's way to list the registration "
     "flows; it names no account and creates none. Allowed by the lead and listed every time with its time"),
    ("the app's own account data", own_account_data,
     "the one account-data entry of the app the lead allows (APP_ACCOUNT_DATA, judged key by key on the diff), or an "
     "older build's per-device marker emptied to {}"),
    ("token refresh", lambda r, c: r["method"] == "POST" and r["path"].endswith("/refresh"),
     "renews this Mac's own access token"),
    ("own device name", lambda r, c: r["method"] == "PUT" and r["path"].endswith(f"/devices/{c.device}"),
     "names this Mac's own device"),
    ("presence", lambda r, c: (r["method"] == "PUT" and r["path"].endswith("/status") and "/presence/" in r["path"])
     or (r["method"] == "GET" and r["path"].endswith("/sync")),
     "presence the app sets for itself (a presence PUT or /sync's set_presence), allowed by the brief and reported "
     "with the value; a change to the status message is never allowed (checked on the diff)"),
    ("read state of an opened room", lambda r, c: opened_room(r, c) and (
        "/receipt/" in r["path"] or r["path"].endswith("/read_markers")
        or r["path"].endswith("/account_data/m.marked_unread")),
     "a receipt, read marker or cleared 'marked unread' in a room the row opened and scrolled: the user reading it. "
     "Only in that stage and only for those rooms"),
]


def allowed_change(change: Dict[str, Any], stage: str, c: Context) -> Optional[str]:
    """The reason a snapshot difference is expected, or None."""
    path = change["path"]
    alice = c.a.alice.user_id
    if path[0] == "account_data" and len(path) > 1 and (path[1] in APP_ACCOUNT_DATA or path[1].startswith(LEGACY_MARKER)):
        return marker_change(change, c)
    if path[0] == "keys" and path[1] == f"device {alice} {c.device}":
        return "this Mac's own device keys"
    if path[0] == "devices" and path[1] == c.device:
        return "this Mac's own device"
    if path[0] == "presence" and path[1] in ("presence",):
        return "presence the app set (reported)"
    if path[0] == "rooms" and stage == "rooms" and path[1] in c.opened and len(path) > 2:
        if path[2] in ("unread", "unread_threads"):
            return "unread counts of an opened room after its receipt"
        if path[2] == "receipts" and len(path) > 3 and path[3].endswith(alice):
            return "alice's receipt in an opened room"
        if path[2] == "account_data" and len(path) > 3 and path[3] in ("m.fully_read", "m.marked_unread"):
            return "the read marker or 'marked unread' of an opened room"
    return None


def describe(request: Dict[str, Any], c: Context) -> str:
    """One line for a write: when, stage, method, path with names for rooms, and what it carried (never secrets)."""
    path = request["path"]
    for room, name in c.names.items():
        path = path.replace(room, f"<{name}>")
    body = request["sent"]
    carried = ""
    if isinstance(body, dict):
        if "/sendToDevice/" in path:
            targets = {u: sorted(d) for u, d in (body.get("messages") or {}).items()}
            carried = f" to {targets}"
        elif path.endswith("/keys/upload"):
            parts = [f"device_keys for {body['device_keys'].get('device_id')}" if body.get("device_keys") else "",
                     f"{len(body.get('one_time_keys') or {})} one-time keys" if body.get("one_time_keys") else "",
                     "fallback key" if body.get("fallback_keys") else ""]
            carried = " (" + ", ".join(p for p in parts if p) + ")"
        elif "/presence/" in path:
            carried = f" {json.dumps(body)[:120]}"
        elif "/filter" in path:
            carried = f" filter {json.dumps(body, sort_keys=True)[:600]}"
        elif path.endswith("/keys/claim"):
            carried = f" claims {{{', '.join(f'{u}: {sorted(d)}' for u, d in (body.get('one_time_keys') or {}).items())}}}"
        elif "/room_keys/" in path:
            rooms = (body.get("rooms") or {}) if "rooms" in body else {}
            count = sum(len(r.get("sessions") or {}) for r in rooms.values()) if rooms else len(body.get("sessions") or {})
            carried = f" ?{request['query']} {count} sessions" + (f" auth_data {json.dumps(body.get('auth_data'))[:200]}"
                                                                   if "auth_data" in body else "")
        else:
            carried = f" {json.dumps(body, sort_keys=True)[:200]}"
    elif request["method"] == "GET":
        carried = f" ?{request['query'][:80]}" if "set_presence" in request["query"] else ""
    token = "" if request.get("authorized", True) else " (no access token)"
    return f"{request['wall']} [{request['stage']}] {request['method']} {path}{token} -> {request['status']}{carried}"


def cause(change: Dict[str, Any], writes: List[Dict[str, Any]]) -> List[str]:
    """The stage's write requests whose path names a part of the changed path (heuristic: the account-data type, the
    room, the key or rule id), as the likely cause of a difference."""
    words = [p for p in change["path"] if len(p) > 3]
    hits = [w for w in writes if any(word in w["path"] or (isinstance(w["sent"], dict) and word in json.dumps(w["sent"]))
                                     for word in words[1:3])]
    return [f"{w['wall']} {w['method']} {w['path'][:90]}" for w in hits[:3]]


def short(value: Any) -> str:
    text = json.dumps(value, sort_keys=True) if not isinstance(value, str) else value
    return text if len(text) <= 160 else text[:157] + "..."


class Judge:
    """Snapshots, diffs and judges stage by stage, and writes each stage's result to OUT as soon as it is known."""

    def __init__(self, t: Row, a: Account, proxy: Proxy, c: Context, links: Connections, recorder: Recorder):
        self.t, self.a, self.proxy, self.c, self.links, self.recorder = t, a, proxy, c, links, recorder
        self.folder = OUT / datetime.now().strftime("%Y%m%d-%H%M%S")
        self.folder.mkdir(parents=True, exist_ok=True)
        self.last = snapshot(a)
        self.failures: List[str] = []
        self.summary: List[str] = []
        self.hits_seen = 0

    def emit(self, line: str) -> None:
        print(f"  | {line}", flush=True)
        with open(self.folder / "report.md", "a") as handle:
            handle.write(line + "\n")

    def stage(self, stage: str, what: str) -> None:
        """Snapshots, diffs against the stage before, and judges the differences and the stage's write requests."""
        now = snapshot(self.a)
        changes = diff(self.last, now)
        self.last = now
        self.c.live_devices = set(now["devices"])
        writes = [r for r in self.proxy.seen(stage) if is_write(r)]
        everything = self.proxy.seen(stage)
        bad_changes, ok_changes = [], []
        for change in changes:
            reason = allowed_change(change, stage, self.c)
            line = (f"{' / '.join(self.name(p) for p in change['path'])}: {short(change['before'])} -> "
                    f"{short(change['after'])}")
            if reason:
                ok_changes.append(f"{line}  [allowed: {reason}]")
            else:
                found = cause(change, writes)
                bad_changes.append(line + (f"  [likely request: {'; '.join(found)}]" if found else "  [no request of "
                                                                                               "the stage names it]"))
        bad_writes, ok_writes = [], []
        for request in writes:
            entry = next((name for name, match, _ in ALLOWED if match(request, self.c)), None)
            (ok_writes if entry else bad_writes).append(describe(request, self.c) + (f"  [allowed: {entry}]" if entry else ""))
        third = [v for v in self.links.found.values() if v.startswith(stage + ":")]
        # The watcher must have looked, and been seen to see the app's connections, before "no third party" counts.
        blind = self.links.problems(stage)
        if blind:
            self.failures.append(f"{stage}: the connection watcher cannot vouch for the stage: {'; '.join(blind)}")
        hits = list(self.recorder.hits[self.hits_seen:])
        self.hits_seen += len(hits)
        third += [f"recorder (identity server / integration manager URL): {h}" for h in hits]
        self.emit(f"\n## Stage {stage}: {what}\n")
        self.emit(f"{len(everything)} requests through the proxy ({len(writes)} writes); {len(changes)} differences "
                  f"from the stage before; lsof polls so far {self.links.polls}, this stage "
                  f"{self.links.stage_polls.get(stage, 0)} ({self.links.stage_proven.get(stage, 0)} seeing the proxy)"
                  + (f"; WATCHER: {'; '.join(blind)}" if blind else ""))
        for title, items in (("NOT ALLOWED differences", bad_changes), ("NOT ALLOWED writes", bad_writes),
                             ("allowed differences", ok_changes), ("allowed writes", ok_writes),
                             ("third-party requests (lsof and the recorder)", third)):
            if items:
                self.emit(f"\n{title}:")
                for item in items:
                    self.emit(f"- {item}")
        claims = [describe(r, self.c) for r in everything if r["path"].endswith("/keys/claim")]
        backup = [describe(r, self.c) for r in everything if "/room_keys/" in r["path"] and r["method"] != "GET"]
        filters = [describe(r, self.c) for r in everything if "/filter" in r["path"] and r["method"] != "GET"]
        self.emit(f"\n/keys/claim by the app this stage: {len(claims)}" + "".join(f"\n- {x}" for x in claims))
        self.emit(f"key backup writes this stage (none allowed: the row never enters the recovery key or verifies): "
                  f"{len(backup)}" + "".join(f"\n- {x}" for x in backup))
        self.emit(f"filters stored this stage: {len(filters)}" + "".join(f"\n- {x}" for x in filters))
        probes = [describe(r, self.c) for r in everything if r["path"].endswith("/register")]
        self.emit(f"registration requests this stage: {len(probes)}" + "".join(f"\n- {x}" for x in probes))
        online = sorted({urllib.parse.parse_qs(r["query"]).get("set_presence", ["(none: online)"])[0]
                         for r in everything if r["path"].endswith("/sync")})
        if online:
            self.emit(f"presence the app's syncs ask for: {', '.join(online)}"
                      + ("; alice shows as online to others from the moment she signs in" if any(
                          v.startswith(("online", "(none")) for v in online) else ""))
        reads = sorted({f"{r['method']} {self.squash(r['path'])}" for r in everything if not is_write(r)})
        self.emit("\nreads: " + ", ".join(reads))
        (self.folder / f"{stage}.json").write_text(json.dumps({"changes": changes, "writes": writes}, default=str,
                                                              indent=1))
        problems = len(bad_changes) + len(bad_writes) + len(third)
        self.summary.append(f"{stage}: {len(bad_changes)} disallowed differences, {len(bad_writes)} disallowed writes, "
                            f"{len(third)} third-party connections; allowed: {len(ok_changes)} differences, "
                            f"{len(ok_writes)} writes")
        self.t.note(f"stage {stage} ({what}): " + self.summary[-1]
                    + (f"; first: {(bad_changes + bad_writes + third)[0][:300]}" if problems else ""))
        if problems:
            self.failures.append(f"{stage}: {(bad_changes + bad_writes + third)[0][:200]}")

    def name(self, part: str) -> str:
        return f"<{self.c.names[part]}>" if part in self.c.names else part

    def squash(self, path: str) -> str:
        path = re.sub(r"![^/]+", "{room}", path)
        path = re.sub(r"@[^/]+", "{user}", path)
        return re.sub(r"/\$[^/]+", "/{event}", path)


# MARK: The unified log


ENDPOINT = re.compile(r"(?:https?://)?\b((?:\d{1,3}\.){3}\d{1,3}|\[[0-9a-f:]+\]|[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,})[:.](\d{2,5})\b"
                      r"|https?://([a-z0-9.-]+)", re.I)


def log_scan(t: Row, pids: List[int], proxy_port: int, words: List[str]) -> Tuple[List[str], List[str], int]:
    """The unified log since the row began of `pids` (`kit.LeakScan`: only a read that returned the app's own debug
    marker counts): the network endpoints that libnetwork and CFNetwork name in it
    other than the proxy (weak: macOS often writes a host as <private>), and which of `words` appear anywhere (by
    length only; the words never go into evidence)."""
    entries = t.leak_scan.checked_entries(pids)
    elsewhere: List[str] = []
    leaked: List[str] = []
    values = [w for w in words if w]
    for entry in entries:
        message = entry.get("eventMessage", "")
        hit = next((w for w in values if w in message), None)
        if hit:
            leaked.append(f"pid {entry.get('processID')} {entry.get('subsystem', '')}/{entry.get('category', '')}: "
                          f"a secret or text of {len(hit)} chars")
        if str(entry.get("subsystem", "")).startswith(("com.apple.network", "com.apple.CFNetwork", "app.fabric")):
            for match in ENDPOINT.finditer(message):
                host = match.group(1) or match.group(3) or ""
                port = match.group(2) or ""
                # Loopback is lsof's to judge (it sees each connection's remote port; a log line names the local end
                # too), and app.fabric.* are the app's own identifiers, not hosts.
                if host in ("127.0.0.1", "localhost", "[::1]") or host.lower().startswith("app.fabric"):
                    continue
                if re.fullmatch(r"\d+\.\d+", f"{host}.{port}") or host.lower().endswith((".swift", ".framework", ".dylib")):
                    continue
                label = f"{host}:{port}" if port else host
                if label not in elsewhere:
                    elsewhere.append(label)
    return elsewhere, leaked, len(entries)


# MARK: Waiting for quiet


def idle(t: Row, proxy: Proxy, what: str, minimum: float = 0.0) -> float:
    """Waits until no request but /sync has come for QUIET_S seconds and a sync is in flight or recent, and at least
    `minimum` seconds have passed; returns the seconds waited. A stage that never goes quiet is noted, not failed: the
    diff that follows still judges every request."""
    started = time.monotonic()

    def quiet() -> bool:
        return (time.monotonic() - started >= minimum and proxy.quiet_for() >= QUIET_S
                and time.monotonic() - proxy.last_sync < 120)
    try:
        t.wait(f"{what}: sync to go idle ({QUIET_S} s with no request but /sync)", quiet, IDLE_LIMIT_S, interval=1)
    except Fail:
        t.note(f"{what}: never went idle within {IDLE_LIMIT_S} s (last request other than /sync "
               f"{proxy.quiet_for():.0f} s ago); judged anyway")
    return time.monotonic() - started


# MARK: Driving the window


# How long the rooms stage leaves an opened room at its newest message, with the stand-in attending, for its receipt:
# the app's dwell is 1 s of a row being seen; the rest is the receipt's round trip on a loaded Mac.
READ_WAIT_S = 20.0


def wait_for_receipt(t: Row, proxy: Proxy, stage: str, room: str, name: str) -> str:
    """Waits until the app sent a receipt for `room` in `stage`, at most READ_WAIT_S; says which happened."""
    def receipted() -> bool:
        return any(f"/rooms/{room}/receipt/" in r["path"] for r in proxy.seen(stage))
    started = time.monotonic()
    try:
        t.wait(f"the receipt of “{name}” after it was shown with the stand-in attending", receipted, READ_WAIT_S)
    except Fail:
        t.note(f"“{name}”: no receipt within {READ_WAIT_S:g} s of being shown with the stand-in attending")
        return f"no receipt within {READ_WAIT_S:g} s"
    return f"receipt after {time.monotonic() - started:.1f} s"


def settings_rows(app: kit.App) -> List[Dict[str, Any]]:
    window = d7.settings_window(app)
    nodes = app.tree()
    listing = next((n for n in d7.inside(nodes, window) if n["role"] == "AXList"
                    and n.get("description") == "Settings sections"), None)
    if listing is None:
        return []
    return [n for n in nodes if n["role"] == "AXRow" and n["path"].rsplit("/", 1)[0] == listing["path"]]


def pane_name(app: kit.App, row: Dict[str, Any]) -> str:
    """The name a Settings sections row reads: its first element with a title or description."""
    return next((n.get("title") or n.get("description") for n in app.tree() if n["path"].startswith(row["path"] + "/")
                 and (n.get("title") or n.get("description"))), "") or (row.get("title") or row.get("description") or "")


def settings_title(app: kit.App) -> str:
    """The Settings window's title, which names the pane it shows."""
    nodes = app.tree()
    window = d7.settings_window(app, nodes)
    node = next((n for n in nodes if window and n["path"] == window), None)
    return (node or {}).get("title") or ""


def every_settings_pane(t: Row, app: kit.App) -> List[str]:
    """Opens Settings and selects each pane row in turn (the rows after the account, Add Account… and the separator),
    waiting for the pane's words to change; returns what each pane's first words were."""
    name = kit.plist_value(app.row.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    t.wait("the Settings window", lambda: d7.settings_window(app), 30)
    # A read of the sidebar under load can come back short (a window still drawing its list), and indexing into it
    # failed. The list counts as complete once two reads in a row agree, and every later read waits for that many rows.
    reads: List[int] = []

    def complete_rows() -> List[Dict[str, Any]]:
        listed = settings_rows(app)
        reads.append(len(listed))
        return listed if listed and len(reads) > 1 and reads[-1] == reads[-2] else []
    rows = t.wait("the Settings sections' rows, read twice the same", complete_rows, 30)
    seen: List[str] = []
    for index in range(3, len(rows)):
        target = t.wait(f"the Settings sections' {len(rows)} rows", lambda: (lambda listed: listed[index] if len(listed) >= len(rows) else None)(settings_rows(app)), 30)
        name = pane_name(app, target)
        d7.act(t, app, "select", lambda: target, f"Settings row {index}", 30)
        # A pane that never showed was never looked at: the stage would vouch for a pane it did not open. It shows when
        # the Settings window is titled for it (each pane titles the window, row K6S), which holds also for the pane
        # Settings opens on, whose selection changes nothing on screen (2026-11-16: "Settings pane 3 to show" waited for
        # the window's words to change while the first pane already showed).
        t.wait(f"Settings pane {index} (“{name}”) to show, the window titled for it",
               lambda: (lambda title: bool(title) and bool(name) and (title.startswith(name) or name.startswith(title)))(
                   settings_title(app)), 20)
        texts = [s for s in d7.settings_texts(app) if len(s) > 3]
        seen.append(f"row {index}: " + " | ".join(texts[1:4])[:100])
        t.wait(f"pane {index} to settle", lambda: not any(s.endswith("…") and s.startswith(("Checking", "Loading", "Reading"))
                                                          for s in d7.settings_texts(app)), 30)
    return seen


CLOSERS = ("Cancel", "Not Now", "Close", "Done")


def press_and_cancel(t: Row, app: kit.App, title: str) -> str:
    """Presses `title` in Settings, then the first of CLOSERS that appears in any window; returns what happened and
    what the press opened (the windows' words that were not there before)."""
    present = [n for n in d7.settings_nodes(app) if title in (n.get("title"), n.get("description"))]
    if not present:
        # The stage names this sheet; a run that could not open it has not judged what opening it does.
        raise Fail(f"Settings did not offer “{title}”, so the sheets stage could not open it")
    before = set(app.texts())
    d7.press_in_settings(t, app, title, 30)

    def closer() -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if n["role"] == "AXButton" and n.get("enabled", True)
                     and (n.get("title") in CLOSERS or n.get("description") in CLOSERS)
                     and (n.get("title") or n.get("description")) not in before), None)
    try:
        button = t.wait(f"a {'/'.join(CLOSERS)} after “{title}”", closer, 30)
    except Fail:
        opened = [s for s in app.texts() if s not in before][:8]
        return f"“{title}” pressed; nothing to cancel appeared; new words in the windows: {opened or 'none'}"
    opened = [s for s in app.texts() if s not in before and len(s) > 3][:6]
    label = button.get("title") or button.get("description")
    d7.act(t, app, "press", closer, f"the {label} button after “{title}”", 30)
    return f"“{title}” opened ({' | '.join(opened)[:200]}) and was closed with {label}"


def scroll(t: Row, app: kit.App, pages: int) -> int:
    """Scrolls the open room's timeline up by `pages` screens through its scroll bar's page-up part (AXDecrementPage),
    as B7 does: the scroll area lists AXScrollUpByPage but refuses it (-25205). Returns the pages pressed."""
    nodes = app.tree()
    table = d7.messages_table(nodes)
    if table is None:
        return 0
    area = table["path"].rsplit("/", 1)[0]
    part = next((n["path"] for n in nodes if n["subrole"] == "AXDecrementPage" and n["path"].startswith(area + "/")), None)
    if part is None:
        return 0
    done = 0
    for _ in range(pages):
        if app.ax("press", f"path={part}", check=False).returncode == 0:
            done += 1
        time.sleep(0.5)
    return done


# MARK: The row


@row("A12", "Signing in to an existing account changes nothing on it that the user did not ask for", unlocked=True)
def a12(t: Row) -> None:
    server = presence_server(t)
    recorder = Recorder(t.instance.port_base + 8)
    proxy = Proxy(server, t.instance.port_base + 9)
    try:
        a12_body(t, server, proxy, recorder)
    finally:
        proxy.close()
        recorder.close()


def settle_synapse_counts(t: Row, a: Account, judge: "Judge") -> None:
    """On Synapse (`run.py --server synapse`), waits until the account's snapshot has held for one rotation of
    Synapse's unread counts and takes it as the baseline. Synapse applies receipts and new push actions to its unread
    summaries in a background job every 30 s, so counts read right after the build may still change with nothing acting;
    tuwunel computes them when asked. The row's meaning is unchanged: every stage is still judged against a snapshot."""
    held = {"view": judge.last, "since": time.monotonic()}

    def settled() -> bool:
        now = snapshot(a)
        if diff(held["view"], now):
            held.update(view=now, since=time.monotonic())
            return False
        return time.monotonic() - held["since"] >= 31
    t.wait("the account's snapshot to hold through one rotation of Synapse's unread counts (30 s)", settled, 240, 5)
    judge.last = held["view"]
    t.note("Synapse: the snapshot held for 31 s before the stages began (its unread counts rotate every 30 s)")


def a12_body(t: Row, server: kit.Server, proxy: Proxy, recorder: Recorder) -> None:
    a = build(t, server, recorder)
    c = Context(a)
    links = Connections(t, [t.instance.port_base + 9])
    judge = Judge(t, a, proxy, c, links, recorder)
    t.note(f"outside the app: alice has {len(a.rooms)} rooms, {len(judge.last['devices'])} devices, backup "
           f"{judge.last['backup']['current']['version']} with {judge.last['backup']['current'].get('count')} sessions, "
           f"{len(judge.last['account_data'])} global account-data types; report in {judge.folder}")
    if isinstance(server, kit.SynapseServer):
        settle_synapse_counts(t, a, judge)
    # The snapshot must be stable: two in a row with nothing acting must not differ.
    control = diff(judge.last, snapshot(a))
    t.check(not control, f"control: two snapshots with nothing acting show {len(control)} differences"
            + (f" (first {control[0]['path']})" if control else ""))

    # Stage sign-in: the app signs in on an empty data folder and sits until sync is idle.
    stage = "sign-in"
    proxy.set_stage(stage)
    links.stage = stage
    t.leak_scan = kit.LeakScan(t)
    app = t.launch()
    c.device = steps.sign_in(t, app, Via(proxy.url), a.alice)
    app.wait_for("the main window after signing in", 90, role="AXRadioButton", label="Home")
    waited = idle(t, proxy, stage, minimum=20)
    judge.stage(stage, f"signed in on an empty data folder as device {c.device}, then idle {waited:.0f} s")
    (judge.folder / "SIGN-IN-DONE").write_text("\n".join(judge.summary) + "\n")

    # Stage agent: quit; the background agent runs alone for a few minutes.
    stage = "agent"
    proxy.set_stage(stage)
    links.stage = stage
    d7.quit_app(t, app)
    agent = t.wait("the background agent to run after Quit", t.agent_pid, 60)
    waited = idle(t, proxy, stage, minimum=AGENT_ALONE_S)
    syncs = sum(1 for r in proxy.seen(stage) if r["path"].endswith("/sync"))
    judge.stage(stage, f"the window quit; the agent (pid {agent}) alone for {waited:.0f} s, {syncs} syncs")

    # Stage relaunch.
    stage = "relaunch"
    proxy.set_stage(stage)
    links.stage = stage
    app = t.launch(attention="idle")
    app.wait_for("the main window after relaunch", 90, role="AXRadioButton", label="Home")
    waited = idle(t, proxy, stage, minimum=20)
    judge.stage(stage, f"relaunched on the same data folder, idle {waited:.0f} s")

    # Stage rooms: open several rooms and scroll, someone looking at the window (the copy's attention stand-in attends
    # from the first room the row opened until the stage ends, so receipts may go out only for those rooms, only here).
    # Each room is left at its newest message, with the stand-in attending, until its receipt went out or
    # READ_WAIT_S passed, and only then scrolled: every run measures "opening a room marks it read" the same way, not
    # by how fast the row moved on.
    stage = "rooms"
    proxy.set_stage(stage)
    links.stage = stage
    names = {"general": "General", "enc chat": "Design review", "highlight": "Highlights", "favourite": "Q3 planning"}
    opened = []
    for key, name in names.items():
        try:
            d7.open_room(t, app, name)
        except Fail as failure:
            raise Fail(f"the rooms stage could not open “{name}”, so it cannot judge what opening it does: "
                       f"{failure}") from None
        room = a.rooms[key]
        c.opened.append(room)
        if len(c.opened) == 1:
            app.set_attention("attended")
        read = wait_for_receipt(t, proxy, stage, room, name)
        pages = scroll(t, app, 4)
        opened.append(f"{name} ({read}; {pages} pages up)")
    waited = idle(t, proxy, stage, minimum=20)
    app.set_attention("idle")
    receipted = sorted({c.names.get(r, r) for r in c.opened for q in proxy.seen(stage)
                        if f"/rooms/{r}/receipt/" in q["path"]})
    judge.stage(stage, f"opened and scrolled {', '.join(opened)} with the stand-in attending; idle {waited:.0f} s; "
                       f"receipts sent in {', '.join(receipted) or 'none of them'}")

    # Stage settings: every pane, nothing changed.
    stage = "settings"
    proxy.set_stage(stage)
    links.stage = stage
    panes = every_settings_pane(t, app)
    waited = idle(t, proxy, stage, minimum=20)
    judge.stage(stage, f"opened Settings and {len(panes)} panes ({'; '.join(panes)[:400]}); idle {waited:.0f} s")

    # Stage sheets: the verification and recovery sheets opened and cancelled.
    stage = "sheets"
    proxy.set_stage(stage)
    links.stage = stage
    d7.open_privacy(t, app)
    t.wait("the Privacy pane to finish reading", lambda: not any(
        s in d7.settings_texts(app) for s in ("Checking your key backup…", "Checking your account's security…",
                                             "Loading your recovery settings…")), 60)
    results = [press_and_cancel(t, app, title) for title in ("Verify This Mac…", "Enter Recovery Key…")]
    d7.close_settings(t, app)
    waited = idle(t, proxy, stage, minimum=20)
    judge.stage(stage, "; ".join(results) + f"; idle {waited:.0f} s")
    t.leak_scan.mark()

    # Stage final quit: the window quits again and the agent runs alone; what either sends now is judged too, not
    # filed under a stage already judged.
    stage = "final quit"
    proxy.set_stage(stage)
    links.stage = stage
    d7.quit_app(t, app)
    agent = t.wait("the background agent to run after the final Quit", t.agent_pid, 60)
    waited = idle(t, proxy, stage, minimum=AGENT_ALONE_S)
    syncs = sum(1 for r in proxy.seen(stage) if r["path"].endswith("/sync"))
    judge.stage(stage, f"the window quit; the agent (pid {agent}) alone for {waited:.0f} s, {syncs} syncs")

    # The unified log of every process of the row's bundle: network endpoints other than the proxy, and secrets or
    # message texts (matched here, never in a predicate).
    pids = sorted(set(links.every_pid) | {app.pid for app in t.apps})
    elsewhere, leaked, read = log_scan(t, pids, t.instance.port_base + 9, a.secrets + a.texts)
    t.note(f"unified log: {read} entries of the bundle's processes {[(p, links.every_pid.get(p, 'Fabric')) for p in pids]}; "
           f"network endpoints other than the proxy named there: {elsewhere or 'none'}")
    if elsewhere:
        judge.failures.append(f"the unified log names network endpoints other than the homeserver: {elsewhere[:5]}")
    t.note("third-party: recorder hits " + (str(recorder.hits) if recorder.hits else "none")
           + f"; lsof saw {len(links.found)} endpoints other than the proxy over {links.polls} polls")
    for line in judge.summary:
        t.note(line)
    if leaked:
        judge.failures.append(f"secrets or message text in the unified log: {leaked[:3]}")
    if judge.failures:
        raise Fail(f"{len(judge.failures)} stage(s) changed the account or wrote what is not on the allow-list "
                   f"(report {judge.folder / 'report.md'}): " + " | ".join(judge.failures))
