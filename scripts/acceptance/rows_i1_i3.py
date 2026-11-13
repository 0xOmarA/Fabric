"""I1 to I3. Performance on a large account: launch, scrolling ten thousand messages, first sync.

The three rows share one large account on the instance's tuwunel. `fill` makes it once over the client-server API and
keeps the server's database under the main checkout's `.build/acceptance-large-account/<key>/`; every later run clones
that folder (an APFS clone, `cp -c`) instead of filling again. The key changes with `FILL_VERSION`, `SHAPE` and the
tuwunel binary, so a change to either fills a new one.

    /usr/bin/python3 scripts/acceptance/rows_i1_i3.py fill [--port 18949]   # fill the cache now (rows do it if missing)

Limits (docs/REQUIREMENTS.md has no number: it asks for "super performant" and rules that "wall-clock and footprint
figures are non-gating reports; no test passes or fails on them"; the numbers are the budget table of
docs/architecture/40-edge-and-surface.md). So each row gates only on what it can count or see (requests before the
first frame, rooms listed, history reached) and reports every time against its target, marked within or OVER.

Taking the figures on a quiet machine (no compile, no test run, no other acceptance instance; `ps -A -o %cpu` summing
under about 100, that is one core of sixteen), with the screen unlocked and nobody using the Mac:

    /usr/bin/python3 scripts/acceptance/rows_i1_i3.py fill          # once; 2.5 minutes on the busy machine, 165 MB
    for row in I3 I1 I2; do scripts/acceptance.sh --only $row --instance 1 --no-build; done

Run each row three times and quote the median of each figure; the first run after a reboot warms the disk cache.
I1's five launches give its own p50 and p95. Each row signs in and does a whole first sync, so a run of all three
takes about three first syncs plus I2's scroll (see the row results for the times this machine measured).
"""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import random
import re
import shutil
import socket
import sqlite3
import subprocess
import sys
import threading
import time
import urllib.error
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any, Callable, Dict, Iterable, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row

# MARK: The large account

FILL_VERSION = 1
SHAPE = {
    "members": 60,            # users besides main and peer
    "small_rooms": 300,       # unencrypted rooms of main and two members
    "encrypted_rooms": 60,    # encrypted rooms of main and `encrypted_members` members
    "encrypted_members": 20,
    "direct_rooms": 20,       # direct chats of main and peer
    "spaces": 4,              # spaces of main; each lists `space_children` small rooms, the first also the last space
    "space_children": 12,
    "big_messages": 10_000,   # messages in the one big room
    "big_members": 40,
}
PREFIX = "LA"                 # every room name starts with it, so the window's rows of the account are found by name
BIG_ROOM = f"{PREFIX} ten thousand messages"
MAIN_BUILD = kit.TOOLS.resolve().parent / ".build"
CACHE_ROOT = MAIN_BUILD / "acceptance-large-account"
PARALLEL = 16


def uptime_ns() -> int:
    """CLOCK_UPTIME_RAW, the clock the app's suite report stamps its first frame with (ES 1.10)."""
    return time.clock_gettime_ns(time.CLOCK_UPTIME_RAW)


def call(base: str, method: str, path: str, token: Optional[str] = None, body: Optional[dict] = None) -> Dict[str, Any]:
    """One request, retried on 429, 5xx and refused connections (tuwunel under a fully busy machine)."""
    last: Optional[Exception] = None
    for attempt in range(8):
        try:
            return matrix.request(base, method, path, token, body, timeout=120)
        except matrix.MatrixError as error:
            last = error
            if error.status == 429:
                try:
                    time.sleep(json.loads(error.body).get("retry_after_ms", 500) / 1000)
                except ValueError:
                    time.sleep(0.5)
                continue
            if error.status < 500:
                raise
        except (urllib.error.URLError, OSError) as error:
            last = error
        time.sleep(0.2 * (attempt + 1))
    raise RuntimeError(f"{method} {path} failed after retries: {last}")


def each(work: Iterable[Callable[[], Any]], workers: int = PARALLEL) -> List[Any]:
    with ThreadPoolExecutor(max_workers=workers) as pool:
        return [f.result() for f in [pool.submit(w) for w in work]]


def message_content(n: int) -> Dict[str, Any]:
    """Message `n` of the big room: mixed lengths and kinds, each body starting with its five-digit number."""
    number = f"{n:05d}"
    if n % 13 == 0:
        return {"msgtype": "m.text", "body": f"{number} formatted: bold, a link and code",
                "format": "org.matrix.custom.html",
                "formatted_body": f"{number} formatted: <b>bold</b>, <a href=\"https://example.org/{n}\">a link</a> "
                                  f"and <code>code()</code>"}
    if n % 17 == 0:
        return {"msgtype": "m.emote", "body": f"{number} waves at the room"}
    if n % 11 == 0:
        return {"msgtype": "m.text", "body": f"{number} three lines\nthe second line of {n}\nand the third"}
    if n % 7 == 0:
        sentence = f"This is a longer message, number {n}, that wraps over several lines in the transcript. "
        return {"msgtype": "m.text", "body": number + " " + sentence * 5}
    return {"msgtype": "m.text", "body": f"{number} short message"}


def fill(base: str, log: Callable[[str], None] = print) -> Dict[str, Any]:
    """Fills an empty server at `base` with the large account; returns its manifest."""
    started = time.monotonic()
    token = kit.REGISTRATION_TOKEN

    def register(localpart: str) -> Dict[str, str]:
        user = matrix.register(base, localpart, "pw-" + uuid.uuid4().hex[:16], token)
        return {"user_id": user.user_id, "password": user.password, "token": user.token, "device_id": user.device_id}

    names = ["main", "peer"] + [f"member{i:03d}" for i in range(SHAPE["members"])]
    log(f"registering {len(names)} users")
    users = each([lambda n=n: register(n) for n in names])
    main, peer, members = users[0], users[1], users[2:]

    def create(creator: Dict[str, str], body: Dict[str, Any]) -> str:
        return call(base, "POST", "/_matrix/client/v3/createRoom", creator["token"], body)["room_id"]

    def public(name: str, encrypted: bool = False, space: bool = False) -> Dict[str, Any]:
        body: Dict[str, Any] = {"preset": "public_chat", "name": name, "visibility": "private"}
        if encrypted:
            body["initial_state"] = [{"type": "m.room.encryption", "state_key": "",
                                      "content": {"algorithm": "m.megolm.v1.aes-sha2"}}]
        if space:
            body["creation_content"] = {"type": "m.space"}
        return body

    # tuwunel refuses a user's concurrent room creations, so each creator creates its rooms one after another and the
    # creators run in parallel.
    plan: List[Tuple[str, int, Dict[str, str], Dict[str, Any]]] = []
    for i in range(SHAPE["small_rooms"]):
        plan.append(("small", i, members[i % len(members)], public(f"{PREFIX} small {i:03d}")))
    for i in range(SHAPE["encrypted_rooms"]):
        plan.append(("encrypted", i, members[(i * 7) % len(members)], public(f"{PREFIX} encrypted {i:03d}", True)))
    for i in range(SHAPE["direct_rooms"]):
        plan.append(("direct", i, peer, {"preset": "private_chat", "is_direct": True, "invite": [main["user_id"]],
                                          "visibility": "private"}))
    for i in range(SHAPE["spaces"]):
        plan.append(("space", i, main, public(f"{PREFIX} space {i}", space=True)))
    plan.append(("big", 0, peer, public(BIG_ROOM)))
    by_creator: Dict[str, List[Tuple[str, int, Dict[str, str], Dict[str, Any]]]] = {}
    for item in plan:
        by_creator.setdefault(item[2]["user_id"], []).append(item)
    log(f"creating {len(plan)} rooms with {len(by_creator)} creators")
    rooms: Dict[str, Dict[int, str]] = {"small": {}, "encrypted": {}, "direct": {}, "space": {}, "big": {}}

    def create_all(items: List[Tuple[str, int, Dict[str, str], Dict[str, Any]]]) -> None:
        for kind, index, creator, body in items:
            rooms[kind][index] = create(creator, body)

    each([lambda items=items: create_all(items) for items in by_creator.values()])
    small = [rooms["small"][i] for i in range(SHAPE["small_rooms"])]
    encrypted = [rooms["encrypted"][i] for i in range(SHAPE["encrypted_rooms"])]
    direct = [rooms["direct"][i] for i in range(SHAPE["direct_rooms"])]
    spaces = [rooms["space"][i] for i in range(SHAPE["spaces"])]
    big = rooms["big"][0]

    def join(user: Dict[str, str], room: str) -> None:
        call(base, "POST", f"/_matrix/client/v3/join/{matrix.quote(room)}", user["token"], {})

    small_members = [[members[(2 * i + 1) % len(members)]] for i in range(len(small))]
    encrypted_members = [[members[(i + k) % len(members)] for k in range(1, SHAPE["encrypted_members"])]
                         for i in range(len(encrypted))]
    joins = [(main, r) for r in small + encrypted + direct + [big]]
    joins += [(m, r) for r, ms in zip(small, small_members) for m in ms]
    joins += [(m, r) for r, ms in zip(encrypted, encrypted_members) for m in ms]
    joins += [(m, big) for m in members[:SHAPE["big_members"]]]
    log(f"{len(joins)} joins")
    each([lambda u=u, r=r: join(u, r) for u, r in joins])
    call(base, "PUT", f"/_matrix/client/v3/user/{matrix.quote(main['user_id'])}/account_data/m.direct", main["token"],
         {peer["user_id"]: direct})

    log("spaces and their children")
    children = []
    for s, space in enumerate(spaces):
        listed = small[s * SHAPE["space_children"]:(s + 1) * SHAPE["space_children"]]
        if s == 0 and len(spaces) > 1:
            listed = listed + [spaces[-1]]
        children += [(space, child) for child in listed]
    each([lambda s=s, c=c: call(base, "PUT", f"/_matrix/client/v3/rooms/{matrix.quote(s)}/state/m.space.child/"
                                f"{matrix.quote(c)}", main["token"], {"via": ["localhost"]}) for s, c in children])

    def send(user: Dict[str, str], room: str, content: Dict[str, Any], kind: str = "m.room.message") -> str:
        return call(base, "PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/{kind}/{uuid.uuid4().hex}",
                    user["token"], content)["event_id"]

    log(f"sending {SHAPE['big_messages']} messages to the big room")
    senders = [peer, main] + members[:SHAPE["big_members"]]
    big_events: Dict[int, str] = {}
    lanes = PARALLEL

    def lane(k: int) -> None:
        for n in range(1 + k, SHAPE["big_messages"] + 1, lanes):
            big_events[n] = send(senders[n % len(senders)], big, message_content(n))

    each([lambda k=k: lane(k) for k in range(lanes)], workers=lanes)

    log("one recent message per room")
    recent: Dict[str, Tuple[Dict[str, str], str]] = {}

    def recent_text(user: Dict[str, str], room: str, n: int) -> None:
        recent[room] = (user, send(user, room, {"msgtype": "m.text", "body": f"recent message {n}"}))

    def recent_encrypted(user: Dict[str, str], room: str) -> None:
        content = {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": uuid.uuid4().hex * 4,
                   "session_id": uuid.uuid4().hex, "sender_key": uuid.uuid4().hex, "device_id": user["device_id"]}
        recent[room] = (user, send(user, room, content, "m.room.encrypted"))

    work: List[Callable[[], Any]] = []
    work += [lambda r=r, ms=ms, n=n: recent_text(ms[0], r, n) for n, (r, ms) in enumerate(zip(small, small_members))]
    work += [lambda r=r: recent_text(peer, r, 0) for r in direct]
    work += [lambda r=r, ms=ms: recent_encrypted(ms[0], r) for r, ms in zip(encrypted, encrypted_members)]
    each(work)

    log("receipts")

    def receipt(user: Dict[str, str], room: str, event: str) -> None:
        call(base, "POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(event)}",
             user["token"], {})

    chooser = random.Random(7)
    receipts = [(main, room, event) for i, (room, (_, event)) in enumerate(sorted(recent.items())) if i % 2 == 0]
    receipts += [(m, big, big_events[chooser.randint(1, SHAPE["big_messages"])]) for m in members[:SHAPE["big_members"]]]
    receipts += [(main, big, big_events[SHAPE["big_messages"] - 40])]
    each([lambda u=u, r=r, e=e: receipt(u, r, e) for u, r, e in receipts])
    took = time.monotonic() - started
    log(f"filled in {took:.0f} s")
    return {"users": users, "main": 0, "peer": 1, "small_rooms": small, "encrypted_rooms": encrypted,
            "direct_rooms": direct, "spaces": spaces, "big_room": big, "big_first_event": big_events[1],
            "big_messages": SHAPE["big_messages"], "joined_rooms": len(small) + len(encrypted) + len(direct) + 1,
            "fill_seconds": round(took, 1), "shape": SHAPE, "fill_version": FILL_VERSION}


def cache_key() -> str:
    version = kit.run([str(kit.TUWUNEL), "--version"], check=False).stdout.strip()
    material = json.dumps([FILL_VERSION, SHAPE, version, kit.TUWUNEL.stat().st_size, kit.REGISTRATION_TOKEN])
    return hashlib.sha256(material.encode()).hexdigest()[:16]


def folder_bytes(folder: Path) -> int:
    return sum(f.stat().st_size for f in folder.rglob("*") if f.is_file())


def large_account(work: Path, port: int, log: Callable[[str], None] = print) -> Tuple[Path, Dict[str, Any]]:
    """The cached large account: its database folder and manifest, filled first (on `port`, in `work`) when no run has
    filled it yet. One machine-wide lock per key, so two runs never fill the same one."""
    key = cache_key()
    cache = CACHE_ROOT / key
    CACHE_ROOT.mkdir(parents=True, exist_ok=True)
    fd = os.open(CACHE_ROOT / f"{key}.lock", os.O_RDWR | os.O_CREAT, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        if not (cache / "manifest.json").exists():
            shutil.rmtree(work, ignore_errors=True)
            server = kit.Server(work, port).start()
            try:
                manifest = fill(server.url, log)
            finally:
                server.stop()
            manifest["db_bytes"] = folder_bytes(work / "db")
            staging = CACHE_ROOT / f"{key}.staging"
            shutil.rmtree(staging, ignore_errors=True)
            staging.mkdir()
            kit.run(["/bin/cp", "-cR", str(work / "db"), str(staging / "db")], timeout=600)
            (staging / "manifest.json").write_text(json.dumps(manifest, indent=1))
            os.rename(staging, cache)
            shutil.rmtree(work, ignore_errors=True)
            log(f"large account filled in {manifest['fill_seconds']} s, database {manifest['db_bytes'] / 1e6:.0f} MB, "
                f"kept in {cache}")
    finally:
        os.close(fd)
    return cache / "db", json.loads((cache / "manifest.json").read_text())


def large_server(t: Row) -> Tuple[kit.Server, Dict[str, Any]]:
    """The row's own server on a clone of the large account (filling the cache first if needed)."""
    db, manifest = large_account(t.folder / "fill", t.instance.port_base + 9, t.note)
    t.note(f"large account: {manifest['joined_rooms']} joined rooms ({len(manifest['encrypted_rooms'])} encrypted, "
           f"{len(manifest['direct_rooms'])} direct) and {len(manifest['spaces'])} spaces, {len(manifest['users'])} "
           f"users, {manifest['big_messages']} messages in “{BIG_ROOM}”; filled once in {manifest['fill_seconds']} s, "
           f"database {manifest['db_bytes'] / 1e6:.0f} MB")
    server = kit.Server(t.folder / f"server{len(t.servers)}", t.instance.port_base + len(t.servers))
    server.folder.mkdir(parents=True, exist_ok=True)
    kit.run(["/bin/cp", "-cR", str(db), str(server.folder / "db")], timeout=600)
    t.servers.append(server.start())
    return server, manifest


def joined(manifest: Dict[str, Any]) -> int:
    """The rooms main is joined to, spaces included (the server's joined_rooms answers the same number)."""
    return manifest["joined_rooms"] + len(manifest["spaces"])


def main_user(server_url: str, manifest: Dict[str, Any]) -> matrix.User:
    u = manifest["users"][manifest["main"]]
    return matrix.User(server_url, u["user_id"], u["password"], u["token"], u["device_id"])


# MARK: What the network saw


class CountingProxy:
    """A TCP proxy on `port` in front of `upstream`: every connection and every HTTP request the app makes passes it,
    stamped on CLOCK_UPTIME_RAW as it arrives."""

    def __init__(self, port: int, upstream: int):
        self.port, self.upstream = port, upstream
        self.url = f"http://127.0.0.1:{port}"
        self.lock = threading.Lock()
        self.connections: List[int] = []
        self.requests: List[Tuple[int, str, str]] = []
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
            with self.lock:
                self.connections.append(uptime_ns())
            try:
                server = socket.create_connection(("127.0.0.1", self.upstream), timeout=10)
                server.settimeout(None)
            except OSError:
                client.close()
                continue
            self.open += [client, server]
            threading.Thread(target=self._client_side, args=(client, server), daemon=True).start()
            threading.Thread(target=self._pipe, args=(server, client), daemon=True).start()

    def _client_side(self, client: socket.socket, server: socket.socket) -> None:
        """Forwards the client's bytes and counts its requests (HTTP/1.1: a head, then Content-Length bytes)."""
        pending, body_left = b"", 0
        try:
            while True:
                data = client.recv(65536)
                if not data:
                    break
                server.sendall(data)
                pending += data
                while True:
                    if body_left:
                        taken = min(body_left, len(pending))
                        pending, body_left = pending[taken:], body_left - taken
                        if body_left:
                            break
                    end = pending.find(b"\r\n\r\n")
                    if end < 0:
                        break
                    head, pending = pending[:end].decode("latin-1"), pending[end + 4:]
                    method, _, rest = head.partition(" ")
                    path = rest.split(" ", 1)[0].split("?", 1)[0]
                    with self.lock:
                        self.requests.append((uptime_ns(), method, path))
                    match = re.search(r"(?im)^content-length:\s*(\d+)", head)
                    body_left = int(match.group(1)) if match else 0
        except OSError:
            pass
        finally:
            for s in (client, server):
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

    @staticmethod
    def _pipe(source: socket.socket, target: socket.socket) -> None:
        try:
            while True:
                data = source.recv(65536)
                if not data:
                    break
                target.sendall(data)
        except OSError:
            pass
        finally:
            try:
                target.shutdown(socket.SHUT_WR)
            except OSError:
                pass

    def between_all(self, start: int, end: int) -> Tuple[List[int], List[Tuple[int, str, str]]]:
        """The connections opened and the requests sent from `start` until before `end`."""
        with self.lock:
            return ([c for c in self.connections if start <= c < end],
                    [r for r in self.requests if start <= r[0] < end])

    def between(self, start: int, end: int) -> List[Tuple[int, str, str]]:
        with self.lock:
            return [r for r in self.requests if start <= r[0] < end]

    def close(self) -> None:
        self.running = False
        for s in self.open:
            try:
                s.close()
            except OSError:
                pass
        self.sock.close()


# MARK: What the app reported


class SignpostWatch(kit.LogWatch):
    """`log stream` of every Fabric process's signposts and of the launch's no-refresh notice. The log labels each test
    copy with the path of whichever copy it saw first, so entries are picked by process id afterwards, never by path."""

    def __init__(self) -> None:  # noqa: super().__init__ is replaced: the command differs
        self.entries = []
        self.lock = threading.Lock()
        predicate = ('subsystem BEGINSWITH "app.fabric.mac" AND (eventType == "signpostEvent" OR '
                     'eventMessage CONTAINS "no display refresh")')
        self.process = subprocess.Popen(["/usr/bin/log", "stream", "--style", "ndjson", "--level", "debug",
                                         "--signpost", "--predicate", predicate], stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, text=True)
        self.thread = threading.Thread(target=self._read, daemon=True)
        self.thread.start()
        time.sleep(1.0)

    def intervals(self, name: str, pid: Optional[int] = None) -> List[Dict[str, Any]]:
        """The closed intervals called `name`, as {start, end, ms, thread}, paired by signpost id; timestamps are
        microseconds of the log's wall clock."""
        begins: Dict[Tuple[int, Any], Dict[str, Any]] = {}
        found = []
        for e in self.matching(lambda e: e.get("signpostName") == name and (pid is None or e.get("processID") == pid)):
            key = (e.get("processID"), e.get("signpostID"))
            if e.get("signpostType") == "begin":
                begins[key] = e
            elif e.get("signpostType") == "end" and key in begins:
                b = begins.pop(key)
                start, end = log_us(b["timestamp"]), log_us(e["timestamp"])
                found.append({"start": start, "end": end, "ms": (end - start) / 1000, "thread": b.get("threadID")})
        return found

    def messages(self, text: str, pid: Optional[int] = None) -> List[Dict[str, Any]]:
        return self.matching(lambda e: text in e.get("eventMessage", "") and (pid is None or e.get("processID") == pid))


def log_us(stamp: str) -> int:
    """Microseconds since the epoch of a `log` ndjson timestamp ("2026-11-13 10:51:13.385929-0800")."""
    from datetime import datetime
    return int(datetime.strptime(stamp, "%Y-%m-%d %H:%M:%S.%f%z").timestamp() * 1_000_000)


def report_lines(path: Path) -> List[Dict[str, Any]]:
    """The suite report the app appends one JSON line per launch milestone to (`FABRIC_APP_REPORT`)."""
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text().splitlines() if line.startswith("{")]


def milestone(path: Path, event: str) -> Optional[Dict[str, Any]]:
    return next((m for m in report_lines(path) if m.get("event") == event), None)


def cpu_seconds(pid: int) -> float:
    """The processor time `pid` used so far, as ps reads it from the kernel ([[dd-]hh:]mm:ss.ss)."""
    out = kit.run(["/bin/ps", "-o", "time=", "-p", str(pid)], check=False).stdout.strip()
    if not out:
        return 0.0
    days, _, clock = out.rpartition("-")
    parts = [float(p) for p in clock.split(":")]
    seconds = sum(value * 60 ** i for i, value in enumerate(reversed(parts)))
    return seconds + (int(days) * 86400 if days else 0)


def percentile(values: List[float], p: float) -> float:
    ordered = sorted(values)
    if not ordered:
        return 0.0
    return ordered[min(len(ordered) - 1, max(0, int(round(p / 100 * len(ordered) + 0.5)) - 1))]


def against(value: float, limit: float, unit: str) -> str:
    return f"{value:.1f} {unit} against {limit:g} {unit}: {'within' if value <= limit else 'OVER'}"


QUIET = ("a figure taken while the machine is busy is not evidence; the header of scripts/acceptance/rows_i1_i3.py "
         "says how to take them on a quiet machine")


# MARK: The account store, read from outside


def store_read(t: Row, sql: str) -> Optional[int]:
    """One integer from the account store, opened read-only beside the app (the report test does the same)."""
    stores = t.stores()
    if not stores:
        return None
    try:
        connection = sqlite3.connect(f"file:{stores[0]}?mode=ro", uri=True, timeout=2)
        try:
            found = connection.execute(sql).fetchone()
        finally:
            connection.close()
    except sqlite3.Error:
        return None
    return int(found[0]) if found and found[0] is not None else None


def listed(t: Row) -> int:
    return store_read(t, "SELECT COUNT(*) FROM room_list_entry") or 0


def initialized(t: Row) -> bool:
    return store_read(t, "SELECT lifecycle FROM store_meta") == 3


def window_rooms(app: kit.App) -> int:
    """The account's rooms the window's room list shows as rows (by the names the fill gave them)."""
    return sum(1 for n in app.tree() if n["role"] in ("AXRow", "AXCell")
               and (n.get("title", "") + n.get("description", "") + n.get("value", "")).startswith(PREFIX))


# MARK: First sync, shared by I1 to I3


class FirstSync:
    """Signs the large account's main user in on an empty data root, through `proxy`, and times the first sync."""

    def __init__(self, t: Row, server_url: str, manifest: Dict[str, Any], proxy: CountingProxy, report: Path):
        self.t, self.manifest, self.proxy, self.report = t, manifest, proxy, report
        self.user = main_user(server_url, manifest)
        self.app: Optional[kit.App] = None
        self.marks: Dict[str, float] = {}
        self.cpu: Dict[str, float] = {}

    def run(self, window_rows: int = 10, timeout: float = 1200) -> kit.App:
        t = self.t
        app = t.launch(agent=False, extra_env={"FABRIC_APP_REPORT": str(self.report), "FABRIC_SIGNPOSTS": "on"})
        self.app = app
        steps.sign_in(t, app, type("Through", (), {"url": self.proxy.url})(), self.user)
        start = time.monotonic()
        self.start_ns = uptime_ns()
        self.cpu["token"] = cpu_seconds(app.pid)
        want = joined(self.manifest)
        required = {"store60", "initialized", "all"}
        read_window = not kit.screen_locked() and not t.hidden

        def poll() -> bool:
            if not app.alive():
                raise Fail(f"the app ended during its first sync (marks so far: {self.marks})")
            now = time.monotonic() - start
            count = listed(t)
            if "store60" not in self.marks and count >= 60:
                self.marks["store60"] = now
            if "initialized" not in self.marks and initialized(t):
                self.marks["initialized"] = now
            if "all" not in self.marks and count >= want:
                self.marks["all"] = now
            if read_window and "window" not in self.marks and window_rooms(app) >= window_rows:
                self.marks["window"] = time.monotonic() - start
            return required <= set(self.marks)

        try:
            t.wait(f"the first sync of {want} rooms (60 listed, every room listed, store initialized)", poll, timeout,
                   interval=0.5)
        except Fail:
            raise Fail(f"the first sync of {want} rooms did not finish within {timeout:g} s (store lists {listed(t)} "
                       f"rooms, initialized: {initialized(t)}, marks {self.marks})") from None
        self.cpu["synced"] = cpu_seconds(app.pid)
        self.end_ns = uptime_ns()
        if "window" not in self.marks and read_window:
            try:
                t.wait(f"the window to list {window_rows} of the account's rooms", lambda: window_rooms(app) >= window_rows,
                       30)
                self.marks["window"] = time.monotonic() - start
            except Fail:
                t.note(f"the window's room list never showed {window_rows} of the account's rooms although the store "
                       f"lists {listed(t)} (window not refreshed: {'screen locked' if kit.screen_locked() else 'covered or hidden window, or a defect'})")
        return app

    def requests(self) -> List[Tuple[int, str, str]]:
        return self.proxy.between(self.start_ns, self.end_ns)


# MARK: I1


@row("I1", "Nothing is requested before the first frame; launch time on a large account", unlocked=True,
     frames="display")
def i1(t: Row) -> None:
    """Five launches of a signed-in, synced large account behind a counting proxy: no connection and no request may
    reach the proxy before the app's first frame (gating, a count); the launch time is reported against ES-B1."""
    server, manifest = large_server(t)
    proxy = CountingProxy(t.instance.port_base + 5, server.port)
    watch = SignpostWatch()
    t.watches.append(watch)
    try:
        sync = FirstSync(t, server.url, manifest, proxy, t.folder / "report-sync.jsonl")
        app = sync.run()
        t.note(f"first sync through the proxy finished: {listed(t)} rooms listed, store initialized")
        if not kit.screen_locked() and not t.hidden:
            app.select(f"role=AXCell;label={BIG_ROOM}")
            app.wait_for(f"the composer of “{BIG_ROOM}”", 60, role="AXTextArea", label="Message")
            t.note(f"“{BIG_ROOM}” is open, so each launch also reads its cached window of messages")
        app.quit(60)
        launches, signposted = [], []
        for n in range(5):
            report = t.folder / f"report-launch{n}.jsonl"
            launched = uptime_ns()
            again = t.launch(agent=False, extra_env={"FABRIC_APP_REPORT": str(report), "FABRIC_SIGNPOSTS": "on"})
            frame = t.wait(f"launch {n + 1}: the first frame in the app's report",
                           lambda: milestone(report, "firstFrame"), 60)
            t.wait(f"launch {n + 1}: the runtime to start", lambda: milestone(report, "runtimeStarted"), 60)
            at = int(frame["uptimeNanoseconds"])
            connections, requests = proxy.between_all(launched, at)
            deadline_hit = watch.messages("no display refresh showed the launch content in time", again.pid)
            took = (at - launched) / 1e6
            t.check(not connections and not requests,
                    f"launch {n + 1}: no connection and no request reached the proxy before the first frame "
                    f"({len(connections)} connections, {len(requests)} requests"
                    + (f": {', '.join(m + ' ' + p for _, m, p in requests[:5])}" if requests else "")
                    + f"); the first frame showed {frame.get('rooms')} rooms {took:.0f} ms after the launch began")
            t.wait(f"launch {n + 1}: a request after the first frame, so the proxy is on the app's path",
                   lambda: proxy.between(at, uptime_ns()), 60)
            if deadline_hit:
                t.note(f"launch {n + 1}: the window got no display refresh within 2 s (covered or hidden), so the "
                       f"first frame fired on its deadline and this launch time says nothing")
            else:
                launches.append(took)
            interval = watch.intervals("launch.firstFrame", again.pid)
            if interval:
                signposted.append(interval[-1]["ms"])
            again.quit(60)
        if launches:
            t.note(f"launch to first frame (launcher's CLOCK_UPTIME_RAW to the app's, {len(launches)} drawn launches, "
                   f"ES-B1 over 2,000 cached rooms): p50 {against(percentile(launches, 50), 250, 'ms')}; "
                   f"p95 {against(percentile(launches, 95), 350, 'ms')}; {QUIET}")
        else:
            t.note("no launch drew its first frame on a display refresh, so no launch time was taken (window not "
                   "refreshed)")
        if signposted:
            t.note(f"the app's launch.firstFrame signpost (process start of the app role to the frame): "
                   f"{', '.join(f'{v:.0f}' for v in signposted)} ms")
        else:
            t.note("the unified log carried no launch.firstFrame interval of these launches")
    finally:
        proxy.close()


# MARK: I2


def visible_numbers(app: kit.App) -> List[int]:
    """The five-digit numbers of the big room's messages the window's transcript exposes now."""
    return numbers_in(app.tree())


def numbers_in(tree: List[Dict[str, Any]]) -> List[int]:
    found = []
    for n in tree:
        for key in ("value", "title", "description"):
            match = re.search(r"(?<!\d)(\d{5}) ", re.sub("[\u2066-\u2069]", "", n.get(key, "") or ""))
            if match:
                found.append(int(match.group(1)))
                break
    return found


BACK = 1500          # messages I2 pages back through the window
WINDOW_ROWS = 400    # TimelineWindow.maximumRows: the most rows the transcript's window holds
WINDOW_SLACK = 10    # the table's rows besides messages: day dividers, the gap or start row, the typing line
PRESSES = 3          # page-up presses between two reads of the store
READ_EVERY = 15      # seconds between two reads of the window (one read costs seconds on a busy machine)


def big_room_stored(t: Row) -> int:
    """The messages of the store's fullest room (the big room), read-only from outside."""
    return store_read(t, "SELECT COUNT(*) FROM event WHERE type = 'm.room.message' GROUP BY room_nid "
                         "ORDER BY 1 DESC LIMIT 1") or 0


def resident_mb(pid: int) -> float:
    out = kit.run(["/bin/ps", "-o", "rss=", "-p", str(pid)], check=False).stdout.strip()
    return int(out) / 1024 if out.isdigit() else 0.0


def table_rows(app: kit.App, table: str) -> Tuple[int, int]:
    """The transcript table's AXRows and AXChildren counts (axdrive audit to the table's depth: every row of the
    window against the row views it has loaded)."""
    depth = table.count("/")
    result = app.ax("audit", str(depth), check=False)
    for line in result.stdout.splitlines():
        if line.startswith("{"):
            node = json.loads(line)
            if node.get("path") == table:
                return int(node.get("rows") or 0), int(node.get("children") or 0)
    return 0, 0


def permalink(room: str, event: str) -> str:
    return f"https://matrix.to/#/{matrix.quote(room)}/{matrix.quote(event)}?via=localhost"


@row("I2", "Smooth scroll through ten thousand messages", unlocked=True, frames="display")
def i2(t: Row) -> None:
    """Pages the big room back by BACK messages from its live end through the transcript's scroll bar (Accessibility),
    then opens message 00001 by its permalink. Gating: the window shows a message BACK older than where it opened, the
    transcript's table never holds more than WINDOW_ROWS + WINDOW_SLACK rows, and the permalink shows 00001. Reported:
    the app's main-thread updates (ui.apply) against ES-B4 and ES-B16, its resident memory (ps), requests, time."""
    server, manifest = large_server(t)
    proxy = CountingProxy(t.instance.port_base + 5, server.port)
    watch = SignpostWatch()
    t.watches.append(watch)
    try:
        sync = FirstSync(t, server.url, manifest, proxy, t.folder / "report.jsonl")
        app = sync.run()
        app.select(f"role=AXCell;label={BIG_ROOM}")
        app.wait_for(f"the composer of “{BIG_ROOM}”", 60, role="AXTextArea", label="Message")
        newest = t.wait("the newest messages of the big room in the transcript",
                        lambda: [n for n in visible_numbers(app) if n >= manifest["big_messages"] - 60], 60)
        opened = min(visible_numbers(app) or newest)
        goal = opened - BACK
        scroller = TranscriptScroller(t, app)
        table = scroller.found["table"]
        started, since, mark = time.monotonic(), uptime_ns(), time.time() * 1_000_000
        rss = [resident_mb(app.pid)]
        rows_seen: List[Tuple[int, int]] = [table_rows(app, table)]
        state = {"oldest": opened, "presses": 0, "stored": big_room_stored(t), "changed": time.monotonic(),
                 "read": 0.0}
        state["initial"] = state["stored"]
        t.note(f"the transcript opened at messages {opened:05d}..{max(newest):05d}; the store holds {state['stored']} "
               f"of the room's messages; paging back to {goal:05d}")

        cost = {"press": 0.0, "read": 0.0, "reads": 0}

        def progress() -> str:
            presses, reads = max(state["presses"], 1), max(cost["reads"], 1)
            history = sum(1 for r in proxy.between(since, uptime_ns()) if "/messages" in r[2])
            return (f"after {time.monotonic() - started:.0f} s: {state['presses']} page presses at "
                    f"{cost['press'] / presses:.2f} s each, {cost['reads']} window reads at {cost['read'] / reads:.1f} s "
                    f"each, {history} /messages requests, {state['stored'] - state['initial']} older messages in the "
                    f"store, oldest shown {state['oldest']:05d}")

        def paged_back() -> bool:
            began = time.monotonic()
            for _ in range(PRESSES):
                scroller.page_up()
                state["presses"] += 1
            cost["press"] += time.monotonic() - began
            stored = big_room_stored(t)
            if stored != state["stored"]:
                state["stored"], state["changed"] = stored, time.monotonic()
            if time.monotonic() - state["read"] > READ_EVERY or stored - state["initial"] >= BACK:
                began = time.monotonic()
                shown = visible_numbers(app)
                if shown and min(shown) < state["oldest"]:
                    state["oldest"], state["changed"] = min(shown), time.monotonic()
                rows_seen.append(table_rows(app, table))
                rss.append(resident_mb(app.pid))
                cost["read"] += time.monotonic() - began
                cost["reads"] += 1
                state["read"] = time.monotonic()
            if time.monotonic() - state["changed"] > 60:
                raise Fail(f"paging back stalled: for 60 s neither the store nor the window moved; {progress()}")
            return state["oldest"] <= goal

        try:
            t.wait(f"the window to page back to message {goal:05d}", paged_back, 240, interval=0.1)
        except Fail as failure:
            raise Fail(f"{failure}; {progress()}") from None
        t.note(f"paging: {progress()}")
        took = time.monotonic() - started
        history = [r for r in proxy.between(since, uptime_ns()) if "/messages" in r[2]]
        t.check(state["oldest"] <= goal,
                f"paged back {opened - state['oldest']} messages, from {opened:05d} to {state['oldest']:05d}, in "
                f"{state['presses']} page presses and {took:.0f} s; the app fetched them with {len(history)} /messages "
                f"requests and holds {state['stored']} of the room's messages in its store")
        most_rows = max(r for r, _ in rows_seen)
        t.check(most_rows <= WINDOW_ROWS + WINDOW_SLACK,
                f"the transcript's table never held more than {most_rows} rows ({len(rows_seen)} readings of AXRows "
                f"while {state['stored'] - state['initial']} older messages were stored; limit {WINDOW_ROWS} messages "
                f"+ {WINDOW_SLACK})")
        t.note(f"resident memory of the app (ps rss, never gating): {rss[0]:.0f} MB when paging began, at most "
               f"{max(rss):.0f} MB, {rss[-1]:.0f} MB at the end ({len(rss)} readings)")
        apply = [i["ms"] for i in watch.intervals("ui.apply", app.pid) if i["start"] >= mark]
        if apply:
            t.note(f"main-thread updates while paging (ui.apply, {len(apply)}): p99 "
                   f"{against(percentile(apply, 99), 4, 'ms')} (ES-B4 per frame); longest "
                   f"{against(max(apply), 50, 'ms')} (ES-B16's longest main-thread interval); {QUIET}")
        else:
            t.note("the unified log carried no ui.apply interval of the app while paging")
        layout = [i["ms"] for i in watch.intervals("timeline.layout", app.pid) if i["start"] >= mark]
        if layout:
            t.note(f"timeline layout while paging (timeline.layout): {len(layout)} intervals, longest "
                   f"{max(layout):.1f} ms")

        peer = manifest["users"][manifest["peer"]]
        peer_user = matrix.User(server.url, peer["user_id"], peer["password"], peer["token"], peer["device_id"])
        me = main_user(server.url, manifest)
        links = peer_user.create_room(f"{PREFIX} links", invite=[me.user_id])
        me.join(links)
        words = "the first message of the big room"
        href = permalink(manifest["big_room"], manifest["big_first_event"])
        peer_user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(links)}/send/m.room.message/{uuid.uuid4().hex}",
                       {"msgtype": "m.text", "body": f"{words}: {href}", "format": "org.matrix.custom.html",
                        "formatted_body": f'<a href="{href}">{words}</a>'})
        steps.wait_shows(t, app, f"{PREFIX} links", 60)
        app.select(f"role=AXCell;label={PREFIX} links")

        seen_cell: Dict[str, Any] = {}

        def link_element() -> Optional[Dict[str, Any]]:
            tree = app.tree()
            table = next((n["path"] for n in tree if n["role"] == "AXTable" and "Messages" in n.get("description", "")),
                         None)
            if table is None:
                return None
            cell = next((n for n in tree if n["path"].startswith(table + "/") and words in n.get("description", "")
                         and n["role"] != "AXRow"), None)
            if cell is None:
                return None
            seen_cell.update(cell)
            return next((n for n in tree if n["path"].startswith(cell["path"] + "/") and n["role"] == "AXLink"), None)

        try:
            link = t.wait(f"the link “{words}” in “{PREFIX} links”", link_element, 60)
        except Fail as failure:
            dump = t.folder / "links-tree.jsonl"
            dump.write_text("\n".join(json.dumps(n) for n in app.tree()))
            if seen_cell:
                raise Fail(f"message 00001 cannot be opened by its permalink: the transcript shows the message "
                           f"“{seen_cell.get('description', '')[:80]}” ({seen_cell['path']}), but its "
                           f"{seen_cell['role']} has {seen_cell.get('children')} children and no AXLink to press "
                           f"(known defect 1 of acceptance-defects/b7.md); the window's tree is in {dump}") from None
            raise Fail(f"{failure}; the window's tree is in {dump}") from None
        app.press(f"path={link['path']}")
        pressed = time.monotonic()
        t.wait("the window to show message 00001 of the big room", lambda: 1 in visible_numbers(app), 60)
        t.check(1 in visible_numbers(app), f"the permalink to message 00001 showed it "
                                           f"{time.monotonic() - pressed:.1f} s after the link was pressed")
        t.note("left out: paging through all 10,000 one screen at a time (paging is shown working across "
               f"{BACK} messages and {len(history)} requests; 00001 is reached by its permalink), and frame time "
               "(ES-B4: p99 under 8.3 ms, none over 16.7 ms), which no outside reader can measure today: a suite bundle "
               "reports no frame statistics")
    finally:
        proxy.close()


class TranscriptScroller:
    """Scrolls the transcript (the scroll area holding the table labelled "Messages") up by about a page through
    Accessibility, and reads its vertical scroll bar's value (0 at the top, 1 at the bottom). The first step tries, in
    order, the scroll area's AXScrollUpByPage, the scroll bar's decrement page part (AXPress) and the scroll bar's
    AXDecrement, and keeps the first one after which the scroll bar's value fell."""

    WAYS = ("AXScrollUpByPage on the scroll area", "AXPress on the scroll bar's decrement page",
            "AXDecrement on the scroll bar")

    def __init__(self, t: Row, app: kit.App):
        self.t, self.app = t, app
        self.way: Optional[str] = None
        self.last_error = ""
        self.found = self.parts(app.tree())

    def parts(self, tree: List[Dict[str, Any]]) -> Dict[str, str]:
        table = next((n for n in tree if n["role"] in ("AXTable", "AXList", "AXOutline")
                      and "Messages" in (n.get("description", ""), n.get("title", ""))), None)
        if table is None:
            raise Fail("the transcript's table labelled “Messages” is not in the window's Accessibility tree")
        found: Dict[str, str] = {"table": table["path"]}
        path = table["path"]
        while "/" in path:
            path = path.rsplit("/", 1)[0]
            area = next((n for n in tree if n["path"] == path), None)
            if area and area["role"] == "AXScrollArea":
                found["area"] = path
                break
        if "area" not in found:
            raise Fail("the transcript's table is not inside a scroll area")
        bars = [n for n in tree if n["role"] == "AXScrollBar" and n["path"].rsplit("/", 1)[0] == found["area"]]
        if not bars:
            raise Fail("the transcript's scroll area exposes no scroll bar")
        found["bar"] = bars[-1]["path"]
        page = next((n for n in tree if n["subrole"] == "AXDecrementPage" and n["path"].startswith(found["bar"] + "/")),
                    None)
        if page:
            found["page"] = page["path"]
        return found

    def snapshot(self) -> Tuple[List[int], Optional[float]]:
        """The numbered messages the window exposes and the scroll bar's value, from one read of the tree."""
        tree = self.app.tree()
        bar = next((n for n in tree if n["path"] == self.found["bar"] and n["role"] == "AXScrollBar"), None)
        try:
            position = float(bar["value"]) if bar else None
        except ValueError:
            position = None
        return numbers_in(tree), position

    def position(self) -> Optional[float]:
        return self.snapshot()[1]

    def top_row(self) -> str:
        rows = [n for n in self.app.tree() if n["role"] == "AXCell" and n["path"].startswith(self.found["table"] + "/")]
        return rows[0]["description"][:80] if rows else "none"

    def step(self, way: str) -> bool:
        parts = self.found
        if way == self.WAYS[0]:
            result = self.app.ax("action", f"path={parts['area']}", "AXScrollUpByPage", check=False)
        elif way == self.WAYS[1] and "page" in parts:
            result = self.app.ax("press", f"path={parts['page']}", check=False)
        elif way == self.WAYS[2]:
            result = self.app.ax("action", f"path={parts['bar']}", "AXDecrement", check=False)
        else:
            self.last_error = "no such part"
            return False
        self.last_error = f"exit {result.returncode}: {(result.stderr or result.stdout).strip()[:160]}"
        return result.returncode == 0

    def page_up(self) -> None:
        if self.way:
            if not self.step(self.way) and self.last_error[:6] in ("exit 2", "exit 3", "exit 5") and self.app.alive():
                self.t.note(f"page step: axdrive answered {self.last_error}; read the window again and tried again")
                self.t.wait("the app's window to be listed again", lambda: self.app.tree(1), 60)
                self.found = self.parts(self.app.tree())
                if self.step(self.way):
                    return
            if not self.app.alive():
                raise Fail(f"the app ended while scrolling ({self.last_error})")
            if self.last_error and not self.last_error.startswith("exit 0"):
                raise Fail(f"{self.way} was refused although it scrolled before ({self.last_error})")
            return
        tried = []
        for way in self.WAYS:
            before = self.position()
            if not self.step(way):
                tried.append(f"{way}: refused ({self.last_error})")
                continue
            try:
                self.t.wait(f"{way} to move the scroll bar up from {before}",
                            lambda: (self.position() or 1.0) < (before if before is not None else 1.0) - 1e-6, 15)
            except Fail:
                tried.append(f"{way}: accepted, the scroll bar stayed at {self.position()}")
                continue
            self.way = way
            for line in tried:
                self.t.note(line)
            return
        raise Fail(f"no Accessibility way scrolls the transcript ({'; '.join(tried)})")


# MARK: I3


@row("I3", "First sync of a large account", unlocked=True)
def i3(t: Row) -> None:
    """Signs in to the large account on an empty data root through a counting proxy; times a usable sidebar and the
    whole first sync from outside (the store read-only, the window by Accessibility, ps for processor time). Gating:
    the store lists every joined room and becomes initialized. Reported against ES-B18."""
    server, manifest = large_server(t)
    proxy = CountingProxy(t.instance.port_base + 5, server.port)
    watch = SignpostWatch()
    t.watches.append(watch)
    try:
        sync = FirstSync(t, server.url, manifest, proxy, t.folder / "report.jsonl")
        app = sync.run()
        marks, cpu = sync.marks, sync.cpu
        requests = sync.requests()
        syncs = sum(1 for r in requests if r[2].endswith("/sync"))
        t.check(listed(t) >= joined(manifest) and initialized(t),
                f"first sync done: the store lists {listed(t)} rooms and spaces (main joined {joined(manifest)}) and is "
                f"initialized, after {len(requests)} requests ({syncs} to /sync)")
        t.note(f"from the new device on the server: store lists 60 rooms after {marks['store60']:.1f} s "
               f"(ES-B18 first 60 rooms, p95 under 10 s: {against(marks['store60'], 10, 's')}); "
               + (f"the window lists 10 of the account's rooms after {marks['window']:.1f} s; " if "window" in marks
                  else "the window's list was not read (no refresh); ")
               + f"store initialized after "
               f"{against(marks['initialized'], 120, 's')} (ES-B18); every room listed after {marks['all']:.1f} s; "
               f"{QUIET}")
        t.note(f"processor time of the app: {cpu['synced'] - cpu['token']:.1f} s from the new device to fully synced, "
               f"{cpu['synced']:.1f} s since launch (ps); no target")
        apply = [i["ms"] for i in watch.intervals("ui.apply", app.pid)]
        if apply:
            t.note(f"main-thread applies during the sync (ui.apply, ES-B18: no main-thread interval over 50 ms): "
                   f"{len(apply)} applies, longest {against(max(apply), 50, 'ms')}, over 50 ms: "
                   f"{sum(1 for v in apply if v > 50)}")
        else:
            t.note("the unified log carried no ui.apply interval during the sync")
    finally:
        proxy.close()


# MARK: Filling from the command line


def main_cli(argv: List[str]) -> int:
    parser = argparse.ArgumentParser(description="Fills the large account's cache for rows I1 to I3.")
    parser.add_argument("command", choices=["fill", "where"])
    parser.add_argument("--port", type=int, default=18949)
    args = parser.parse_args(argv)
    if args.command == "where":
        print(CACHE_ROOT / cache_key())
        return 0
    work = Path(f"/private/tmp/fabric-acceptance-fill-{os.getpid()}")
    try:
        db, manifest = large_account(work, args.port, lambda m: print(m, flush=True))
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(f"{db}: {manifest['joined_rooms']} joined rooms, filled in {manifest['fill_seconds']} s, "
          f"{manifest['db_bytes'] / 1e6:.0f} MB")
    return 0


if __name__ == "__main__":
    sys.exit(main_cli(sys.argv[1:]))

