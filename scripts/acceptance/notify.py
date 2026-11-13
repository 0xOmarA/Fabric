"""What the notification rows check with, all of it outside the app:

- `SystemLog`: the system's own record of every notification of the notification test identity, read from usernoted's lines
  in the unified log as they happen: each post (`Delivering`, with whether macOS presents it), each banner it showed
  (`Presenting`), Focus's verdict on it (`Resolved event behavior`, with `interruptionSuppression`) and each removal
  (`_removeDelivered: Removed`).
- `Row.delivered()` (kit): Notification Center's delivered list with the text, read by a process of the identifier.
- `dock_badge`: the badge the Dock shows on the row's app, read through the Dock's Accessibility (`AXStatusLabel`).
- `NioPeer`: a matrix-nio client (Tests/Peers/nio) for encrypted rooms: it encrypts with its own Olm and Megolm.

A notification's request identifier is `fab1.<account>.<store tag>.<kind>.<room nid>.<subject>.<n>` (event `e`,
invite `i`, ring `c`, missed call `k`, summary `s`) or `fab1.h.<account>` for a health notice.
"""

from __future__ import annotations

import json
import queue
import re
import subprocess
import threading
import time
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

import kit
import matrix
from matrix import quote  # noqa: F401 - the rows quote room and event IDs through here

REQ = re.compile(r'req:\\?"(fab1\.[^"\\]+)\\?"')
CATEGORY = re.compile(r'category:\\?"([^"\\]*)\\?"')
PRESENT = re.compile(r"shouldPresent: (true|false)")
DND_ID = re.compile(r"identifier: '(fab1\.[^']+)'")
SUPPRESSION = re.compile(r"interruptionSuppression: (\w+)")
MODE = re.compile(r"activeModeUUID: ([0-9A-Fa-f-]+|\(null\))")


def stamp(entry: Dict[str, Any]) -> float:
    return datetime.strptime(entry["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z").timestamp()


@dataclass
class Post:
    """One notification macOS took from the app: its identifier, category, when, and whether it presents it."""
    req: str
    category: str
    at: float
    present: bool
    banner: bool = False
    suppression: Optional[str] = None
    focus_mode: Optional[str] = None

    @property
    def kind(self) -> str:
        parts = self.req.split(".")
        return "h" if parts[1] == "h" else parts[3]

    @property
    def room(self) -> str:
        parts = self.req.split(".")
        return parts[4] if len(parts) == 7 else ""

    @property
    def subject(self) -> str:
        parts = self.req.split(".")
        return parts[5] if len(parts) == 7 else ""


@dataclass
class Removal:
    req: str
    at: float


class SystemLog:
    """usernoted's lines about the notification test identity from now on, parsed into posts, banners, Focus verdicts and
    removals. Only identifiers of `account` (its key, the store folder's name) count once it is set."""

    def __init__(self, t: kit.Row):
        self.t = t
        self.account: Optional[str] = None
        self.watch = t.watch_log(f'process == "usernoted" AND eventMessage CONTAINS "{kit.NOTIFYING}"')

    def ours(self, req: str) -> bool:
        return self.account is None or req.startswith(f"fab1.{self.account}.") or req == f"fab1.h.{self.account}"

    def posts(self, since: float = 0.0, category: Optional[str] = None, kind: Optional[str] = None) -> List[Post]:
        """Every post of the account since `since` (epoch seconds), oldest first, with its banner and Focus verdict."""
        verdicts: Dict[str, tuple] = {}
        banners: Dict[str, int] = {}
        order: List[Post] = []
        for entry in self.watch.matching(lambda e: True):
            message = entry["eventMessage"]
            if "Resolved event behavior=" in message:
                ident = DND_ID.search(message)
                if ident:
                    suppression = SUPPRESSION.search(message)
                    mode = MODE.search(message)
                    verdicts[ident.group(1)] = (suppression.group(1) if suppression else None, mode.group(1) if mode else None)
                continue
            req = REQ.search(message)
            if not req or not self.ours(req.group(1)):
                continue
            if message.startswith("Delivering <NotificationRecord"):
                named = CATEGORY.search(message)
                present = PRESENT.search(message)
                post = Post(req.group(1), named.group(1) if named else "", stamp(entry), present is not None and present.group(1) == "true")
                post.suppression, post.focus_mode = verdicts.get(post.req, (None, None))
                order.append(post)
            elif message.startswith("Presenting <NotificationRecord"):
                banners[req.group(1)] = banners.get(req.group(1), 0) + 1
        seen: Dict[str, int] = {}
        for post in order:
            seen[post.req] = seen.get(post.req, 0) + 1
            post.banner = banners.get(post.req, 0) >= seen[post.req]
        return [p for p in order if p.at >= since and (category is None or p.category == category) and (kind is None or p.kind == kind)]

    def removals(self, since: float = 0.0) -> List[Removal]:
        found = []
        for entry in self.watch.matching(lambda e: e["eventMessage"].startswith("_removeDelivered: Removed")):
            for req in REQ.findall(entry["eventMessage"]):
                if self.ours(req) and stamp(entry) >= since:
                    found.append(Removal(req, stamp(entry)))
        return found

    def wait_post(self, what: str, since: float, timeout: float = 15, category: Optional[str] = None,
                  kind: Optional[str] = None, count: int = 1) -> List[Post]:
        return self.t.wait(what, lambda: (lambda p: p if len(p) >= count else None)(self.posts(since, category, kind)), timeout)

    def describe(self, post: Post, sent: float) -> str:
        shown = "presented as a banner" if post.banner else ("not presented" if not post.present else "delivered")
        focus = f", Focus verdict interruptionSuppression={post.suppression}" if post.suppression else ""
        return (f"usernoted delivered {post.req.split('.', 3)[-1] if post.kind != 'h' else 'a health notice'} "
                f"(category {post.category}) {post.at - sent:.2f} s after the message, {shown}{focus}")


def account_key(t: kit.Row) -> str:
    """The account's key: its store folder's name, which every notification identifier of the account carries."""
    return t.wait("the account's store", t.stores, 20)[0].parent.name


def dock_badge(t: kit.Row) -> Optional[str]:
    """The badge the Dock shows on the row's app ("" for none), None while the Dock shows no item of it."""
    result = kit.run([str(kit.AXDRIVE), "dock", str(t.bundle)], check=False)
    if result.returncode != 0:
        return None
    return json.loads(result.stdout.strip().splitlines()[-1]).get("badge", "")


def by_body(delivered: List[Dict[str, Any]], text: str) -> List[Dict[str, Any]]:
    return [n for n in delivered if text in n.get("body", "")]


def int_frontmost() -> int:
    """The pid of the frontmost application."""
    return int(kit.run([str(kit.AXDRIVE), "frontmost"]).stdout.strip() or "0")


def raise_app(pid: int) -> int:
    """Brings `pid` to the front with its main window key; returns the pid that was frontmost before, to give back."""
    before = int_frontmost()
    kit.run([str(kit.AXDRIVE), "raise", str(pid)], check=False)
    return before


def give_back(pid: int) -> None:
    if pid:
        kit.run([str(kit.AXDRIVE), "raise", str(pid)], check=False)


def idle_seconds() -> float:
    """Seconds since the last keyboard or pointer input anywhere in the session (IOHIDSystem's HIDIdleTime)."""
    out = kit.run(["/usr/sbin/ioreg", "-c", "IOHIDSystem", "-d", "4"], check=False).stdout
    match = re.search(r'"HIDIdleTime" = (\d+)', out)
    return int(match.group(1)) / 1e9 if match else 0.0


class NioPeer:
    """One matrix-nio user on a device of its own, hosted by Tests/Peers/nio/peer_host.py: it encrypts and decrypts
    with its own Olm and Megolm (vodozemac's predecessors, written by others), so an encrypted room's messages reach
    the app only as ciphertext."""

    def __init__(self, t: kit.Row, user, name: str = "nio"):
        python = kit.TOOLS / "venv" / "bin" / "python3"
        host = kit.REPO / "Tests" / "Peers" / "nio" / "peer_host.py"
        self.log = open(t.folder / f"{name}-peer.log", "w")
        self.process = subprocess.Popen([str(python), str(host)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=self.log, text=True, cwd=str(host.parent))
        self.answers: "queue.Queue[dict]" = queue.Queue()
        self.events: List[dict] = []
        self.next_id = 0
        self.user = user
        threading.Thread(target=self._read, daemon=True).start()
        t.cleanups.append(self.close)
        self.call("open_peer", {})
        self.call("login", {"homeserver": user.base, "user_id": user.user_id, "password": user.password,
                            "device_name": "nio peer"})

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            try:
                message = json.loads(line)
            except json.JSONDecodeError:
                continue
            if "event" in message:
                self.events.append(message)
            else:
                self.answers.put(message)

    def call(self, command: str, args: Dict[str, Any], timeout: float = 60) -> Dict[str, Any]:
        self.next_id += 1
        ident = self.next_id
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps({"id": ident, "peer": "p", "cmd": command, "args": args}) + "\n")
        self.process.stdin.flush()
        deadline = time.monotonic() + timeout
        while True:
            try:
                answer = self.answers.get(timeout=max(0.1, deadline - time.monotonic()))
            except queue.Empty:
                raise kit.Fail(f"the nio peer did not answer {command} within {timeout:g} s") from None
            if answer.get("id") != ident:
                continue
            if not answer.get("ok"):
                raise kit.Fail(f"the nio peer refused {command}: {answer.get('error')}")
            return answer.get("result", {})

    def create_room(self, name: str, invite: List[str], encrypted: bool = True, direct: bool = False) -> str:
        return self.call("create_room", {"name": name, "invite": invite, "encrypted": encrypted, "is_direct": direct})["room_id"]

    def sync(self) -> None:
        self.call("sync_once", {})

    def send_text(self, room: str, body: str) -> str:
        self.sync()
        return self.call("send_text", {"room": room, "body": body})["event_id"]

    def close(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
                self.process.wait(10)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()
        self.log.close()


class CuttableLink:
    """A TCP relay between the app and its server that the row can cut: while cut, every open connection is closed and
    new ones are refused (the listener is closed), as when the Mac loses its network; the server itself keeps running,
    so others' messages still arrive at it. `url` is what the app signs in to."""

    def __init__(self, t: kit.Row, server, port: int):
        import socket
        self.socket = socket
        self.target = server.port
        self.port = port
        self.url = f"http://127.0.0.1:{port}"
        self.lock = threading.Lock()
        self.open: List[Any] = []
        self.listener = None
        self.cuts = 0
        t.cleanups.append(self.close)
        self.restore()

    def restore(self) -> None:
        listener = self.socket.socket(self.socket.AF_INET, self.socket.SOCK_STREAM)
        listener.setsockopt(self.socket.SOL_SOCKET, self.socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", self.port))
        listener.listen(64)
        self.listener = listener
        threading.Thread(target=self._accept, args=(listener,), daemon=True).start()

    def _accept(self, listener) -> None:
        while True:
            try:
                client, _ = listener.accept()
            except OSError:
                return
            try:
                upstream = self.socket.create_connection(("127.0.0.1", self.target))
            except OSError:
                client.close()
                continue
            with self.lock:
                self.open += [client, upstream]
            for a, b in ((client, upstream), (upstream, client)):
                threading.Thread(target=self._pipe, args=(a, b), daemon=True).start()

    def _pipe(self, source, sink) -> None:
        try:
            while True:
                data = source.recv(65536)
                if not data:
                    break
                sink.sendall(data)
        except OSError:
            pass
        for end in (source, sink):
            try:
                end.shutdown(self.socket.SHUT_RDWR)
            except OSError:
                pass

    def cut(self) -> None:
        self.cuts += 1
        if self.listener:
            self.listener.close()
            self.listener = None
        with self.lock:
            for connection in self.open:
                try:
                    connection.shutdown(self.socket.SHUT_RDWR)
                    connection.close()
                except OSError:
                    pass
            self.open = []

    def close(self) -> None:
        self.cut()
