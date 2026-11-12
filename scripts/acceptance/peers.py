"""The independent peers of the encryption rows: matrix-nio (with vodozemac) and the vodozemac-based drivers of
Tests/Peers/EI, run in the tools' Python environment and spoken to over JSON lines.

`NioHost(t)` starts `Tests/Peers/nio/peer_host.py`; `host.open(user, extensions)` logs a nio peer in as a new device
of `user` and returns a `NioPeer` whose `call` sends one command and whose `events` lists what its sync delivered.
`Driver(t, "checker.py")` starts one of the EI drivers (checker, ssss_driver, nio_e2ee, identity_driver). Each stops with
the row: it registers itself in the row's watches, which `Row.clean` stops.

Every wait here is bounded: a peer command that never answers fails the row with the command's name.
"""

from __future__ import annotations

import json
import os
import subprocess
import threading
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

import kit
import matrix

PEERS = kit.REPO / "Tests" / "Peers"
EI = PEERS / "EI"
SYNC = PEERS / "sync"
EXT = Path(__file__).resolve().parent / "nio_ext"
DEFAULT_EXTENSIONS = [EI, SYNC, EXT]
PYTHON = kit.TOOLS / "venv" / "bin" / "python3"


class _Lines:
    """A JSON-lines child process: answers by id, events kept in arrival order."""

    def __init__(self, t: kit.Row, argv: List[str], name: str):
        if not PYTHON.exists():
            raise kit.SetupError(f"the tools' Python environment is missing ({PYTHON}); link .tools first")
        self.t = t
        self.name = name
        self.log_path = t.folder / f"{name}.stderr.log"
        env = dict(os.environ)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["TMPDIR"] = str(t.folder) + "/"
        self.process = subprocess.Popen([str(PYTHON), *argv], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=open(self.log_path, "w"), text=True, env=env, cwd=str(t.folder),
                                        start_new_session=True)
        self.answers: Dict[int, Dict[str, Any]] = {}
        self.events: List[Dict[str, Any]] = []
        self.lock = threading.Condition()
        self.next_id = 0
        threading.Thread(target=self._read, daemon=True).start()
        t.watches.append(self)  # Row.clean stops every watch

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            try:
                message = json.loads(line)
            except json.JSONDecodeError:
                continue
            with self.lock:
                if "event" in message:
                    message["_at"] = time.monotonic()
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
                    raise kit.Fail(f"{self.name} {message.get('cmd')} did not answer within {timeout:g} s "
                                   f"(exit {self.process.poll()}): {tail}")
                self.lock.wait(min(left, 0.5))
            answer = self.answers.pop(identifier)
        if not answer.get("ok"):
            raise kit.Fail(f"{self.name} {message.get('cmd')} failed: {answer.get('error')}")
        return answer.get("result") or {}

    def stop(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
            except OSError:
                pass
            try:
                self.process.wait(5)
            except subprocess.TimeoutExpired:
                self.process.kill()


class Driver(_Lines):
    """One EI driver process (`checker.py`, `ssss_driver.py`, `nio_e2ee.py`, `identity_driver.py`)."""

    def __init__(self, t: kit.Row, script: str):
        super().__init__(t, [str(EI / script)], script.removesuffix(".py"))

    def call(self, command: str, timeout: float = 120, **args: Any) -> Dict[str, Any]:
        return self.request({"cmd": command, "args": args}, timeout)


class NioHost(_Lines):
    """One nio peer host; every peer of the row lives on it."""

    def __init__(self, t: kit.Row):
        super().__init__(t, [str(PEERS / "nio" / "peer_host.py")], "nio-host")
        self.count = 0

    def open(self, user: matrix.User, password_login: bool = True, extensions: Optional[List[Path]] = None,
             device_name: str = "nio peer") -> "NioPeer":
        """A nio peer signed in as a new device of `user` (a password login, so the device is its own)."""
        self.count += 1
        name = f"p{self.count}"
        self.request({"peer": name, "cmd": "open_peer", "args": {"extensions": [str(e) for e in (extensions or DEFAULT_EXTENSIONS)]}}, 60)
        peer = NioPeer(self, name, user)
        args: Dict[str, Any] = {"homeserver": user.base, "user_id": user.user_id}
        if password_login:
            args.update(password=user.password, device_name=device_name)
        else:
            args.update(access_token=user.token, device_id=user.device_id)
        peer.device_id = peer.call("login", **args)["device_id"]
        peer.sync()  # uploads the new device's keys
        if EI in (extensions or DEFAULT_EXTENSIONS):
            peer.drain()  # the EI driver captures to-device events from its first call on
        return peer


class NioPeer:
    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host = host
        self.name = name
        self.user = user
        self.user_id = user.user_id
        self.device_id = ""

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.host.request({"peer": self.name, "cmd": command, "args": args}, timeout)

    def events(self, kind: Optional[str] = None) -> List[Dict[str, Any]]:
        with self.host.lock:
            return [e for e in self.host.events if e.get("peer") == self.name and (kind is None or e["event"] == kind)]

    def messages(self, room: str) -> List[Dict[str, Any]]:
        """Room messages nio's sync loop decrypted (or read) in `room`, oldest first."""
        return [e["data"] for e in self.events("room_message") if e["data"].get("room_id") == room]

    def sync(self) -> None:
        """One sync that returns at once (the peer's callbacks record what it brought). Rows that use the EI drivers'
        commands never start nio's own sync loop, since two syncs of one nio client at once corrupt its state."""
        self.call("sync_once", timeout_ms=0)

    def wait_message(self, t: kit.Row, room: str, match: Callable[[Dict[str, Any]], bool], what: str,
                     timeout: float = 30, pump: bool = True) -> Dict[str, Any]:
        def found() -> Optional[Dict[str, Any]]:
            hit = next((m for m in self.messages(room) if match(m)), None)
            if hit is None and pump:
                self.sync()
                hit = next((m for m in self.messages(room) if match(m)), None)
            return hit
        return t.wait(what, found, timeout, interval=0.5)

    # The spec's SAS, spoken by the EI driver over vodozemac (as Tests/FabricCapabilityTests' SpecSas does).

    def to_device(self, user_id: str, device_id: str, event_type: str, content: Dict[str, Any]) -> None:
        self.call("ext_ei_verify_send", type=event_type, user=user_id, device=device_id, content=content)

    def drain(self) -> List[Dict[str, Any]]:
        """Syncs once and answers every to-device event the EI driver captured and no one took yet."""
        return self.call("ext_ei_verify_drain", timeout_s=0)["events"]


class SpecSas:
    """One request-less SAS the peer starts with one device of another user, every step the spec's to-device event."""

    def __init__(self, t: kit.Row, peer: NioPeer, user_id: str, device_id: str):
        import uuid
        self.t, self.peer, self.user_id, self.device_id = t, peer, user_id, device_id
        self.txn = uuid.uuid4().hex
        self.unread: List[Dict[str, Any]] = []
        self.start = {"transaction_id": self.txn, "from_device": peer.device_id, "method": "m.sas.v1",
                      "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"],
                      "message_authentication_codes": ["hkdf-hmac-sha256.v2"],
                      "short_authentication_string": ["decimal", "emoji"]}
        self.own_key = ""
        self.their_key = ""
        self.commitment = ""

    def send(self, event_type: str, content: Dict[str, Any]) -> None:
        self.peer.to_device(self.user_id, self.device_id, event_type, content)

    def begin(self) -> None:
        self.send("m.key.verification.start", self.start)

    def take(self, event_type: str, timeout: float = 30) -> Dict[str, Any]:
        def found() -> Optional[Dict[str, Any]]:
            if not any(e["type"] == event_type for e in self.unread):
                self.unread += [e for e in self.peer.drain() if e.get("sender") == self.user_id
                                and e.get("content", {}).get("transaction_id") == self.txn]
            return next((e for e in self.unread if e["type"] == event_type), None)
        event = self.t.wait(f"the other side's {event_type} at the peer", found, timeout, interval=0.5)
        self.unread.remove(event)
        return event["content"]

    def seen(self) -> List[str]:
        """The flow's event types the peer captured and no step took (a cancel, typically)."""
        self.unread += [e for e in self.peer.drain() if e.get("sender") == self.user_id
                        and e.get("content", {}).get("transaction_id") == self.txn]
        return [e["type"] for e in self.unread]

    def send_key(self) -> None:
        self.commitment = self.take("m.key.verification.accept")["commitment"]
        self.own_key = self.peer.call("ext_ei_sas_create", txn=self.txn)["key"]
        self.send("m.key.verification.key", {"transaction_id": self.txn, "key": self.own_key})

    def codes(self) -> Dict[str, List[int]]:
        self.their_key = self.take("m.key.verification.key")["key"]
        checked = self.peer.call("ext_ei_sas_check_commitment", key=self.their_key, start=self.start,
                                 commitment=self.commitment)
        if not checked["accepted"]:
            raise kit.Fail("the app's SAS key does not match the commitment of its accept")
        self.peer.call("ext_ei_sas_establish", txn=self.txn, key=self.their_key)
        return self.peer.call("ext_ei_sas_codes", txn=self.txn,
                              starter=[self.peer.user_id, self.peer.device_id, self.own_key],
                              accepter=[self.user_id, self.device_id, self.their_key])

    def send_mac(self, keys: List[List[str]]) -> None:
        mac = self.peer.call("ext_ei_sas_mac", txn=self.txn, sender=[self.peer.user_id, self.peer.device_id],
                             receiver=[self.user_id, self.device_id], keys=keys)
        self.send("m.key.verification.mac", mac["content"])

    def their_mac_accepted(self, expected: Dict[str, str]) -> Dict[str, Any]:
        mac = self.take("m.key.verification.mac")
        if sorted(mac.get("mac", {})) != sorted(expected):
            return {"accepted": False, "error": f"the MAC names {sorted(mac.get('mac', {}))}, not {sorted(expected)}"}
        return self.peer.call("ext_ei_sas_check_mac", txn=self.txn, sender=[self.user_id, self.device_id],
                              receiver=[self.peer.user_id, self.peer.device_id], mac=mac, expected=expected)


# The spec's SAS emoji table (client-server API, "SAS method: emoji"), index -> name: the oracle the sheet's emoji are
# compared with, written from the spec, not from Fabric.
SAS_EMOJI = ["Dog", "Cat", "Lion", "Horse", "Unicorn", "Pig", "Elephant", "Rabbit", "Panda", "Rooster", "Penguin",
             "Turtle", "Fish", "Octopus", "Butterfly", "Flower", "Tree", "Cactus", "Mushroom", "Globe", "Moon", "Cloud",
             "Fire", "Banana", "Apple", "Strawberry", "Corn", "Pizza", "Cake", "Heart", "Smiley", "Robot", "Hat",
             "Glasses", "Spanner", "Santa", "Thumbs Up", "Umbrella", "Hourglass", "Clock", "Gift", "Light Bulb", "Book",
             "Pencil", "Paperclip", "Scissors", "Lock", "Key", "Hammer", "Telephone", "Flag", "Train", "Bicycle",
             "Aeroplane", "Rocket", "Trophy", "Ball", "Guitar", "Trumpet", "Bell", "Anchor", "Headphones", "Folder",
             "Pin"]


def encrypted_room_events(user: matrix.User, room: str, sender: str, limit: int = 200) -> List[Dict[str, Any]]:
    """Every non-state event `sender` has in `room` as the server holds it (paged with `user`'s token), oldest first."""
    events: List[Dict[str, Any]] = []
    path = f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?dir=b&limit=100"
    token = None
    while len(events) < limit:
        answer = user.call("GET", path + (f"&from={matrix.quote(token)}" if token else ""))
        chunk = answer.get("chunk", [])
        events.extend(e for e in chunk if e.get("sender") == sender and "state_key" not in e)
        token = answer.get("end")
        if not chunk or not token:
            break
    return list(reversed(events))


def published_keys(user: matrix.User, of: Optional[str] = None) -> Dict[str, Any]:
    """`POST /keys/query` for `of` (default the user itself), as the server answers it to `user`."""
    target = of or user.user_id
    return user.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {target: []}})


def master_key(answer: Dict[str, Any], user_id: str) -> Optional[str]:
    keys = (answer.get("master_keys") or {}).get(user_id, {}).get("keys", {})
    return next(iter(keys.values()), None)


def self_signing_key_id(answer: Dict[str, Any], user_id: str) -> Optional[str]:
    keys = (answer.get("self_signing_keys") or {}).get(user_id, {}).get("keys", {})
    return next(iter(keys.keys()), None)


def device_signed_by_self_signing(answer: Dict[str, Any], user_id: str, device_id: str) -> bool:
    """Whether the server lists a signature on `device_id`'s keys by the user's published self-signing key (the
    signature's presence; its validity is checked by `checker.py` where a row needs that)."""
    key_id = self_signing_key_id(answer, user_id)
    device = (answer.get("device_keys") or {}).get(user_id, {}).get(device_id, {})
    return bool(key_id) and key_id in device.get("signatures", {}).get(user_id, {})
