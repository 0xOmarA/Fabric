"""The other client of the real-app rows: matrix-nio devices on one peer host process (Tests/Peers/nio/peer_host.py),
shared by every row that needs a second person or a second device.

A row used to keep a copy of these classes of its own (C1, C3, D1 to D8, F6, J2 to J4, B10, H, L1 and L2), and none
of the copies read a conversation's history when a sync did not carry an event. tuwunel starts a newly joined room's
timeline at the client's `since`, and a sync after a gap is `limited`: a message sent before the join, or before the
gap, is in no sync of the device, yet the person reads it by opening the conversation, which pages back. B10 failed
twice on 2026-11-15 on exactly that. Here every read of what the device received (`received_messages`,
`wait_message`, `wait_text`, `message`, `messages_named`, `decrypted`) takes what its syncs delivered and, when the
event is not there, the room's history paged back to its beginning (`history`); the answer of a wait says which.

The device's sync is driven by the row (`sync`, or the waits, which sync while they wait), never by nio's own loop
while the EI or sync extensions are loaded, because those extensions sync by themselves and two syncs of one client
corrupt it. Every request is bounded: one that never answers fails the row. The host stops with the row (it adds
itself to the row's watches, which `Row.clean` stops).
"""

from __future__ import annotations

import json
import os
import subprocess
import threading
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Sequence, Set, Tuple

import kit
import matrix
from kit import Fail, Row

PEERS = kit.REPO / "Tests" / "Peers"
NIO_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"
EI = PEERS / "EI"
SYNC = PEERS / "sync"
MEDIA = PEERS / "media"
# This folder's own extensions for the rows: the room keys a device holds (J2's scan of an exported log).
ROWS_EXTENSION = Path(__file__).resolve().parent / "nio_rows"
DEFAULT_EXTENSIONS: Tuple[Path, ...] = (EI, SYNC)
# How many events a history read takes at most, and per page.
HISTORY_MOST = 1000
HISTORY_PAGE = 100


class JsonProcess:
    """A JSON-lines child process in the tools' Python environment: answers by id, events kept in arrival order. It
    adds itself to the row's watches, so `Row.clean` stops it. Every request is bounded."""

    def __init__(self, t: Row, argv: Sequence[str], name: str, label: Optional[str] = None):
        if not NIO_PYTHON.exists():
            raise kit.SetupError(f"the tools' Python environment is missing ({NIO_PYTHON}); link .tools first")
        self.name = label or name
        self.log_path = t.folder / f"{name}.stderr.log"
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", TMPDIR=str(t.folder) + "/")
        with self.log_path.open("w") as log:
            self.process = subprocess.Popen([str(NIO_PYTHON), *argv], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                            stderr=log, text=True, env=env, cwd=str(t.folder), start_new_session=True)
        self.answers: Dict[int, Dict[str, Any]] = {}
        self.events: List[Dict[str, Any]] = []
        self.lock = threading.Condition()
        self.next_id = 0
        threading.Thread(target=self._read, daemon=True).start()
        t.watches.append(self)

    def _read(self) -> None:
        assert self.process.stdout is not None
        with self.process.stdout as stream:
            for line in stream:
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
                    raise Fail(f"{self.name} {message.get('cmd')} did not answer within {timeout:g} s: {tail}")
                self.lock.wait(min(left, 0.5))
            answer = self.answers.pop(identifier)
        if not answer.get("ok"):
            raise Fail(f"{self.name} {message.get('cmd')} failed: {answer.get('error')}")
        return answer.get("result") or {}

    def stop(self) -> None:
        # An early exit still leaves our end of the input pipe open.
        assert self.process.stdin is not None
        try:
            self.process.stdin.close()
            self.process.wait(5)
        except (OSError, subprocess.TimeoutExpired):
            self.process.kill()
            self.process.wait(5)


class NioHost(JsonProcess):
    """One nio peer host process for the row, every device of the row on it, each opened with `extensions` (the
    extension folders the host loads into the device). `peer_class` is the device's class (a row's subclass adds its
    own commands)."""

    def __init__(self, t: Row, extensions: Sequence[Path] = DEFAULT_EXTENSIONS, name: str = "nio-host",
                 peer_class: Optional[type] = None):
        self.t = t
        self.extensions = [Path(e) for e in extensions]
        self.peer_class = peer_class or NioPeer
        self.count = 0
        super().__init__(t, [str(PEERS / "nio" / "peer_host.py")], name, label="nio")

    def open(self, user: matrix.User, device_name: str = "nio peer") -> "NioPeer":
        """A device of `user` signed in with the password (a device of its own), synced once, its keys uploaded; with
        the EI extension loaded, the to-device events it captured on its first call are drained."""
        self.count += 1
        peer = self.peer_class(self, f"p{self.count}", user)
        self.request({"peer": peer.name, "cmd": "open_peer", "args": {"extensions": [str(e) for e in self.extensions]}}, 60)
        peer.device_id = peer.call("login", homeserver=user.base, user_id=user.user_id, password=user.password,
                                   device_name=device_name)["device_id"]
        peer.sync()
        if EI in self.extensions:
            peer.call("ext_ei_verify_drain")  # the EI driver captures to-device events from its first call on
        return peer


def open_peer(t: Row, user: matrix.User, extensions: Sequence[Path] = DEFAULT_EXTENSIONS,
              device_name: str = "nio peer", peer_class: Optional[type] = None) -> "NioPeer":
    """One device of `user` on a host of its own (a row with one other client)."""
    return NioHost(t, extensions, peer_class=peer_class).open(user, device_name)


class NioPeer:
    """One nio device on a `NioHost`."""

    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host, self.name, self.user, self.user_id = host, name, user, user.user_id
        self.device_id = ""
        # The rooms this device's syncs saw it invited to.
        self.invited: Set[str] = set()

    # Commands

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.host.request({"peer": self.name, "cmd": command, "args": args}, timeout)

    def sync(self) -> Dict[str, Any]:
        """One sync that returns at once; its answer (next_batch, joined, invited)."""
        answer = self.call("sync_once", timeout_ms=0)
        self.invited.update(answer.get("invited", []))
        return answer

    def drain(self) -> List[Dict[str, Any]]:
        """Syncs once and returns every to-device event the EI driver captured and no one took yet."""
        return self.call("ext_ei_verify_drain", timeout_s=0)["events"]

    # What its syncs delivered

    def events(self) -> List[Tuple[int, Dict[str, Any]]]:
        """Every event this device's syncs delivered, with its index in the host's list."""
        with self.host.lock:
            return [(i, e) for i, e in enumerate(self.host.events) if e.get("peer") == self.name]

    def synced(self, kind: str, room: Optional[str] = None) -> List[Dict[str, Any]]:
        """The data of every `kind` event (room_message, undecryptable, to_device, invite, …) its syncs delivered, in
        `room` when given, one per event id, oldest first."""
        with self.host.lock:
            found = [e["data"] for e in self.host.events if e.get("peer") == self.name and e["event"] == kind
                     and (room is None or e["data"].get("room_id") == room)]
        unique: Dict[str, Dict[str, Any]] = {}
        for data in found:
            unique.setdefault(data.get("event_id") or json.dumps(data, sort_keys=True), data)
        return list(unique.values())

    def messages(self, room: str) -> List[Dict[str, Any]]:
        """The room messages its syncs delivered in `room` ({event_id, sender, body, decrypted, …}); never the
        history. For what the device read of the conversation, `received_messages`."""
        return self.synced("room_message", room)

    def undecryptable(self, room: str) -> List[Dict[str, Any]]:
        """The Megolm events of `room` its syncs delivered and nio could not decrypt."""
        return self.synced("undecryptable", room)

    def withheld(self, room: str) -> List[Dict[str, Any]]:
        """The contents of the `m.room_key.withheld` notices for `room` it received."""
        return [d.get("content", {}) for d in self.synced("to_device") if d.get("event_type") == "m.room_key.withheld"
                and d.get("content", {}).get("room_id") == room]

    # The room's history

    def history(self, room: str, most: int = HISTORY_MOST) -> List[Dict[str, Any]]:
        """The room's events read backwards from its latest sync to the room's beginning (or `most` events), as a
        client reads a conversation it opens, oldest first; nio decrypts what it can with the keys it holds."""
        events: List[Dict[str, Any]] = []
        token: Optional[str] = None
        while len(events) < most:
            args: Dict[str, Any] = {"room": room, "limit": HISTORY_PAGE}
            if token:
                args["from"] = token
            answer = self.call("room_messages", **args)
            chunk = answer.get("events", [])
            events.extend(dict(e, room_id=room) for e in chunk)
            following = answer.get("end")
            if not chunk or not following or following == token:
                break
            token = following
        return list(reversed(events))

    def received_messages(self, room: str) -> List[Dict[str, Any]]:
        """Every message of `room` this device read: what its syncs delivered, then from the room's history those
        no sync carried. Each carries `read_from`, "its sync" or "the room's history"."""
        synced = [dict(m, read_from="its sync") for m in self.messages(room)]
        seen = {m.get("event_id") for m in synced}
        paged = [dict(e, read_from="the room's history") for e in self.history(room)
                 if e.get("body") is not None and e.get("event_id") not in seen]
        return synced + paged

    def received_undecryptable(self, room: str) -> List[Dict[str, Any]]:
        """The Megolm events of `room` this device could not decrypt, from its syncs or from the room's history."""
        synced = self.undecryptable(room)
        seen = {e.get("event_id") for e in synced}
        return synced + [e for e in self.history(room) if e.get("type") == "m.room.encrypted" and not e.get("decrypted")
                         and e.get("event_id") not in seen]

    def find_message(self, room: str, match: Callable[[Dict[str, Any]], bool]) -> Optional[Dict[str, Any]]:
        """The first message of `room` that `match` picks, after one sync: from the syncs, else from the history."""
        self.sync()
        synced = next((m for m in self.messages(room) if match(m)), None)
        if synced is not None:
            return dict(synced, read_from="its sync")
        return next((dict(e, read_from="the room's history") for e in self.history(room)
                     if e.get("body") is not None and match(e)), None)

    def wait_message(self, t: Row, room: str, match: Callable[[Dict[str, Any]], bool], what: str,
                     timeout: float = 60) -> Dict[str, Any]:
        """Waits for the message `match` picks, syncing and reading the room's history while it waits."""
        return t.wait(what, lambda: self.find_message(room, match), timeout, interval=0.5)

    def wait_text(self, t: Row, room: str, text: str, sender: str, timeout: float = 60) -> Dict[str, Any]:
        """The message `text` from `sender` as this device reads it, from its sync or the room's history."""
        return self.wait_message(t, room, lambda m: m.get("body") == text and m.get("sender") == sender,
                                 f"{self.user_id}'s nio to read “{text}”", timeout)

    def message(self, t: Row, room: str, event_id: str, timeout: float = 90) -> Dict[str, Any]:
        """The room message `event_id` as this device reads it."""
        return self.wait_message(t, room, lambda m: m.get("event_id") == event_id, f"nio to read {event_id}", timeout)

    def messages_named(self, room: str, body: str) -> List[Dict[str, Any]]:
        """Every message of `room` whose body is `body` that this device read, from its syncs or the history."""
        return [m for m in self.received_messages(room) if m.get("body") == body]

    def decrypted(self, room: str) -> Dict[str, str]:
        """event id -> body of the messages of `room` this device read and nio decrypted."""
        return {m["event_id"]: m.get("body") for m in self.received_messages(room) if m.get("decrypted")}

    def wait_invited(self, t: Row, room: str) -> None:
        t.wait(f"{self.user_id}'s nio to receive the invitation to {room} in its sync",
               lambda: room in self.invited or (self.sync() is not None and room in self.invited), 60, interval=0.5)
