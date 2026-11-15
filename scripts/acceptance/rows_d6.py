"""D6: warnings for unverified devices and changed identities, against matrix-nio (vodozemac) peers.

Bob has two nio devices: one that publishes his cross-signing identity and signs itself, and one he never signs. Each
warning is checked in its bad case and in its matching good case, so the row fails either way:

- a message from bob's unsigned device is marked (room list preview and the message's own row), and one from his
  signed device is not;
- the conversation says it holds a device its owner has not verified once the unsigned device exists, and says nothing
  of the kind before;
- after alice verifies bob by emoji in the app's sheet, a send to unchanged bob goes out; after bob resets his
  cross-signing identity, the next send is held with a warning, nothing reaches the server, and alice's signature does
  not move to bob's new master key.

The nio peer helper below (`NioHost`, `NioPeer`, `events_of`) is copied from the D1/D2 rows
(scripts/acceptance/rows_d1_d2.py on the D1 helper's branch), with one change: every peer also loads nio_d6/, whose
command switches off nio's own SAS, which crashes nio's sync on the Mac's verification messages. The SAS steps follow the unrun D3 draft in
.build/acceptance-scout/encryption-drafts, corrected where running it showed otherwise.
"""

from __future__ import annotations

import json
import os
import re
import secrets
import subprocess
import threading
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row


PEERS = kit.REPO / "Tests" / "Peers"
NIO_EXTENSIONS = [PEERS / "EI", PEERS / "sync", Path(__file__).resolve().parent / "nio_d6"]
NIO_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"


class NioHost:
    """One nio peer host process for the row; every peer of the row lives on it. It stops with the row: it adds itself
    to the row's watches, which `Row.clean` stops. Every request is bounded: one that never answers fails the row."""

    def __init__(self, t: Row):
        if not NIO_PYTHON.exists():
            raise kit.SetupError(f"the tools' Python environment is missing ({NIO_PYTHON}); link .tools first")
        self.t = t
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
                      "args": {"extensions": [str(e) for e in NIO_EXTENSIONS]}}, 60)
        peer.device_id = peer.call("login", homeserver=user.base, user_id=user.user_id, password=user.password,
                                   device_name=device_name)["device_id"]
        peer.call("ext_d6_ignore_nio_sas")  # D6: nio's own SAS crashes on the Mac's verification messages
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
    """One nio device. Its sync is driven by the row (`sync`, or `wait_message`, which syncs while it waits), never by
    nio's own loop, because the EI and sync extensions sync by themselves and two syncs of one client corrupt it."""

    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host, self.name, self.user, self.user_id = host, name, user, user.user_id
        self.device_id = ""

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.host.request({"peer": self.name, "cmd": command, "args": args}, timeout)

    def sync(self) -> None:
        self.call("sync_once", timeout_ms=0)

    def messages(self, room: str) -> List[Dict[str, Any]]:
        """Room messages this peer's syncs delivered in `room`, oldest first: {event_id, sender, body, decrypted}."""
        with self.host.lock:
            return [e["data"] for e in self.host.events if e.get("peer") == self.name and e["event"] == "room_message"
                    and e["data"].get("room_id") == room]

    def wait_message(self, t: Row, room: str, match: Callable[[Dict[str, Any]], bool], what: str,
                     timeout: float = 60) -> Dict[str, Any]:
        def found() -> Optional[Dict[str, Any]]:
            hit = next((m for m in self.messages(room) if match(m)), None)
            if hit is None:
                self.sync()
                hit = next((m for m in self.messages(room) if match(m)), None)
            return hit
        return t.wait(what, found, timeout, interval=0.5)


def events_of(user: matrix.User, room: str, sender: str) -> List[Dict[str, Any]]:
    """`sender`'s non-state events in `room` as the server holds them, read with `user`'s token, oldest first."""
    found: List[Dict[str, Any]] = []
    token = None
    for _ in range(10):
        path = f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?dir=b&limit=100"
        answer = user.call("GET", path + (f"&from={matrix.quote(token)}" if token else ""))
        chunk = answer.get("chunk", [])
        found += [e for e in chunk if e.get("sender") == sender and "state_key" not in e]
        token = answer.get("end")
        if not chunk or not token:
            break
    return list(reversed(found))




# MARK: What the server publishes


def published(user: matrix.User, of: str) -> Dict[str, Any]:
    """The server's `/keys/query` answer for `of`, read with `user`'s token."""
    return user.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {of: []}})


def cross_signing_key(answer: Dict[str, Any], kind: str, user_id: str) -> Optional[str]:
    """The key id (`ed25519:<public>`) of `user_id`'s `kind` ("master", "user_signing") key in a `/keys/query` answer."""
    keys = (answer.get(f"{kind}_keys") or {}).get(user_id, {}).get("keys", {})
    return next(iter(keys), None)


def master_signers(alice: matrix.User, bob_id: str) -> Dict[str, Any]:
    """The signatures alice's own user holds on bob's published master key, by key id."""
    master = (published(alice, bob_id).get("master_keys") or {}).get(bob_id, {})
    return master.get("signatures", {}).get(alice.user_id, {})


# MARK: The window

ROOM_LIST = "Rooms"
UNVERIFIED_PREVIEW = "sent a message from an unverified device"
# Words any warning about a device its owner has not verified would use, in the app's own vocabulary
# (Localization/en.strings: "unverified device", "a device bob hasn't verified", "Show Message").
WARNING = re.compile(r"unverified|not verified|hasn't verified|haven't verified|isn't verified|hasn't signed|"
                     r"not signed|Show Message", re.IGNORECASE)
HELD = ("paused this message", "has a new device")


def label(node: Dict[str, Any]) -> str:
    return " ".join(node.get(k) or "" for k in ("title", "description", "value"))


def room_list_path(tree: List[Dict[str, Any]]) -> Optional[str]:
    return next((n["path"] for n in tree if n.get("description") == ROOM_LIST or n.get("title") == ROOM_LIST), None)


def room_row(app: kit.App, name: str) -> str:
    """The room list row of `name` as VoiceOver reads it (name, counts, preview)."""
    tree = app.tree()
    base = room_list_path(tree)
    rows = [label(n) for n in tree if name in label(n) and n["role"] in ("AXRow", "AXCell")
            and (base is None or n["path"].startswith(base + "/"))]
    return max(rows, key=len, default="")


def conversation_texts(app: kit.App) -> List[str]:
    """Everything the windows show outside the room list (the open conversation, its header and banners)."""
    tree = app.tree()
    base = room_list_path(tree)
    return [label(n) for n in tree if label(n).strip() and not (base and (n["path"] == base or n["path"].startswith(base + "/")))]


def transcript_nodes(app: kit.App) -> List[Dict[str, Any]]:
    """The elements inside the open conversation's transcript (the table "Messages", `steps.conversation`), in one
    read; none while no transcript is drawn. Never the room list, a banner or the header."""
    tree = app.tree()
    table = steps.conversation(app, tree).table
    return [n for n in tree if table is not None and n["path"].startswith(table + "/")]


def message_rows(app: kit.App, text: str) -> List[str]:
    """What Accessibility reads for the elements of the transcript that carry the message `text`: the timeline row and
    anything inside it, as "role: label"."""
    return [f"{n['role']}: {label(n).strip()}" for n in transcript_nodes(app) if text in label(n)]


def warned_cells(app: kit.App) -> List[str]:
    """The transcript's message elements whose label carries a warning, as "role: label". A message is an AXCell inside
    AppKit's empty AXRow (TimelineRowCell), so both roles are read; a collapsed message from an unverified device reads
    "Hidden: sent from a device bob hasn't verified." and never its text."""
    return [f"{n['role']}: {label(n).strip()}" for n in transcript_nodes(app)
            if n["role"] in ("AXRow", "AXCell") and WARNING.search(label(n))]


def open_room_by_name(t: Row, app: kit.App, name: str) -> None:
    steps.wait_shows_anywhere(t, app, name, timeout=90)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 45, role="AXTextArea", label="Message")


def send(app: kit.App, text: str) -> None:
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")


class Expectations:
    """Checks that do not stop the row: each is noted, and the row fails at the end with every one that did not hold,
    so one run shows all of D6's warnings rather than the first missing one."""

    def __init__(self, t: Row):
        self.t = t
        self.failed: List[str] = []

    def expect(self, condition: bool, evidence: str) -> None:
        if condition:
            self.t.note(evidence)
        else:
            self.failed.append(evidence)
            self.t.note("DID NOT HOLD: " + evidence)

    def settle(self) -> None:
        if self.failed:
            raise Fail(f"{len(self.failed)} of D6's checks did not hold: " + " | ".join(self.failed))


def stays_absent(t: Row, present: Callable[[], bool], seconds: float) -> bool:
    """Whether `present()` stays false for `seconds`, read every half second (an absence has no event to wait for)."""
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if present():
            return False
        time.sleep(0.5)
    return not present()


# MARK: Emoji verification through the app's sheet

# The spec's SAS emoji table (client-server API, "SAS method: emoji"), index -> name, written from the spec.
SAS_EMOJI = ["Dog", "Cat", "Lion", "Horse", "Unicorn", "Pig", "Elephant", "Rabbit", "Panda", "Rooster", "Penguin",
             "Turtle", "Fish", "Octopus", "Butterfly", "Flower", "Tree", "Cactus", "Mushroom", "Globe", "Moon", "Cloud",
             "Fire", "Banana", "Apple", "Strawberry", "Corn", "Pizza", "Cake", "Heart", "Smiley", "Robot", "Hat",
             "Glasses", "Spanner", "Santa", "Thumbs Up", "Umbrella", "Hourglass", "Clock", "Gift", "Light Bulb", "Book",
             "Pencil", "Paperclip", "Scissors", "Lock", "Key", "Hammer", "Telephone", "Flag", "Train", "Bicycle",
             "Aeroplane", "Rocket", "Trophy", "Ball", "Guitar", "Trumpet", "Bell", "Anchor", "Headphones", "Folder",
             "Pin"]


def sheet_path(app: kit.App) -> str:
    surface = steps.verification_surface(app.tree())
    return surface["path"] if surface else ""


def sheet_texts(app: kit.App) -> List[str]:
    window = sheet_path(app)
    return [label(n).strip() for n in app.tree() if window and n["path"].startswith(window + "/") and label(n).strip()]


def sheet_shows(app: kit.App, text: str) -> bool:
    return any(text in s for s in sheet_texts(app))


def press_in_sheet(t: Row, app: kit.App, title: str, timeout: float = 45) -> None:
    t.wait(f"the Verify sheet's “{title}” button", lambda: sheet_path(app) and app.find(role="AXButton", exact=title),
           timeout)
    app.press(f"role=AXButton;exact={title}")


def take(t: Row, peer: NioPeer, unread: List[Dict[str, Any]], sender: str, txn: str, kind: str,
         timeout: float = 60) -> Dict[str, Any]:
    """The next `kind` to-device event of flow `txn` from `sender` that bob's device received."""
    def found() -> Optional[Dict[str, Any]]:
        if not any(e["type"] == kind for e in unread):
            unread.extend(e for e in peer.call("ext_ei_verify_drain", timeout_s=0)["events"]
                          if e.get("sender") == sender and e.get("content", {}).get("transaction_id") == txn)
        return next((e for e in unread if e["type"] == kind), None)
    event = t.wait(f"the Mac's {kind} at bob's device", found, timeout, interval=0.5)
    unread.remove(event)
    return event["content"]


def verify_by_emoji(t: Row, app: kit.App, bob: NioPeer, identity: Dict[str, Any], alice: matrix.User, mac: str) -> None:
    """Bob's signed device asks the Mac to verify; the Mac's sheet compares emoji with vodozemac on bob's side and
    both sides exchange MACs over their device and master keys (spec SAS, hkdf-hmac-sha256.v2)."""
    txn = secrets.token_hex(8)
    unread: List[Dict[str, Any]] = []

    def send_event(kind: str, content: Dict[str, Any]) -> None:
        bob.call("ext_ei_verify_send", type=kind, user=alice.user_id, device=mac, content=content)

    send_event("m.key.verification.request", {"from_device": bob.device_id, "transaction_id": txn,
                                              "timestamp": int(time.time() * 1000), "methods": ["m.sas.v1"]})
    t.wait("the Mac's Verify sheet for bob's request", lambda: sheet_shows(app, "wants to verify with you"), 60)
    press_in_sheet(t, app, "Accept")
    ready = take(t, bob, unread, alice.user_id, txn, "m.key.verification.ready")
    t.check("m.sas.v1" in ready.get("methods", []), f"the Mac answered bob's request with m.key.verification.ready "
                                                    f"{ready.get('methods')}")
    press_in_sheet(t, app, "Compare Emoji")
    start = take(t, bob, unread, alice.user_id, txn, "m.key.verification.start")
    own_key = bob.call("ext_ei_sas_create", txn=txn)["key"]
    commitment = bob.call("ext_ei_sas_commitment", txn=txn, start=start)["commitment"]
    send_event("m.key.verification.accept", {
        "transaction_id": txn, "method": "m.sas.v1", "key_agreement_protocol": "curve25519-hkdf-sha256",
        "hash": "sha256", "message_authentication_code": "hkdf-hmac-sha256.v2",
        "short_authentication_string": ["decimal", "emoji"], "commitment": commitment})
    their_key = take(t, bob, unread, alice.user_id, txn, "m.key.verification.key")["key"]
    send_event("m.key.verification.key", {"transaction_id": txn, "key": own_key})
    bob.call("ext_ei_sas_establish", txn=txn, key=their_key)
    codes = bob.call("ext_ei_sas_codes", txn=txn, starter=[alice.user_id, mac, their_key],
                     accepter=[bob.user_id, bob.device_id, own_key])
    names = [SAS_EMOJI[i] for i in codes["emoji"]]
    t.wait("the sheet's emoji", lambda: sheet_shows(app, "Check that these"), 45)
    shown = [s for s in sheet_texts(app) if s.lower() in (n.lower() for n in SAS_EMOJI)]
    t.note(f"the sheet's emoji {shown or sheet_texts(app)[:12]}; vodozemac on bob's side: {names}")
    mac_content = bob.call("ext_ei_sas_mac", txn=txn, sender=[bob.user_id, bob.device_id], receiver=[alice.user_id, mac],
                           keys=[[f"ed25519:{bob.device_id}", identity["device_key"]],
                                 [f"ed25519:{identity['master']}", identity["master"]]])["content"]
    send_event("m.key.verification.mac", mac_content)
    press_in_sheet(t, app, "They Match")
    their_mac = take(t, bob, unread, alice.user_id, txn, "m.key.verification.mac")
    keys = published(alice, alice.user_id)
    alice_master = cross_signing_key(keys, "master", alice.user_id) or ""
    known = {f"ed25519:{mac}": keys.get("device_keys", {}).get(alice.user_id, {}).get(mac, {}).get("keys", {})
             .get(f"ed25519:{mac}"), alice_master: alice_master.partition(":")[2]}
    expected = {k: v for k, v in known.items() if k in their_mac.get("mac", {}) and v}
    checked = bob.call("ext_ei_sas_check_mac", txn=txn, sender=[alice.user_id, mac], receiver=[bob.user_id, bob.device_id],
                       mac=their_mac, expected=expected)
    t.check(bool(checked.get("accepted")) and len(expected) == len(their_mac.get("mac", {})),
            f"vodozemac on bob's side accepts the Mac's SAS MAC over {sorted(their_mac.get('mac', {}))} "
            f"({checked.get('error', 'ok')})")
    send_event("m.key.verification.done", {"transaction_id": txn})
    t.wait("the sheet to say Verified.", lambda: sheet_shows(app, "Verified."), 45)
    press_in_sheet(t, app, "Done")
    t.note("alice verified bob by emoji: the Mac's sheet said “Verified.” after bob's MAC, and bob accepted the Mac's")


# MARK: The row


@row("D6", "Warnings for unverified devices and changed identities", unlocked=True)
def d6(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    host = NioHost(t)
    signed = host.open(bob, device_name="bob's signed laptop")
    identity = signed.call("ext_ei_verify_identity", password=bob.password)
    t.note(f"bob's nio device {signed.device_id} published his cross-signing identity (master {identity['master'][:8]}…) "
           f"and signed itself")
    e = Expectations(t)

    scan = kit.LeakScan(t)
    app = t.launch(agent=False)
    mac = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys and alice's cross-signing identity on the server",
           lambda: steps.keys_uploaded(alice, mac) and cross_signing_key(published(alice, alice.user_id), "user_signing",
                                                                          alice.user_id), 90)
    name = f"Trust room {secrets.token_hex(2)}"
    room = signed.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    alice.join(room)
    open_room_by_name(t, app, name)
    t.wait("bob's laptop (nio) to know the Mac's device",
           lambda: mac in signed.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)

    # Good case for the message mark and the room statement: bob has only his signed device.
    good = f"from bob's signed laptop {secrets.token_hex(3)}"
    signed.call("send_text", room=room, body=good)
    steps.wait_transcript_shows(t, app, name, good, timeout=90)
    preview = t.wait("the room list preview of bob's message",
                     lambda: any(w in room_row(app, name) for w in (good, UNVERIFIED_PREVIEW)) and room_row(app, name), 60)
    e.expect(UNVERIFIED_PREVIEW not in preview, f"good case: the room list reads “{preview}” for a message from bob's "
                                                f"signed device, with no unverified-device warning")
    rows = message_rows(app, good)
    e.expect(bool(rows) and not any(WARNING.search(r) for r in rows),
             f"good case: the message row from bob's signed device reads {rows[:1]}, with no warning")
    quiet = [s for s in conversation_texts(app) if WARNING.search(s)]
    e.expect(not quiet, f"good case: nothing in the conversation speaks of an unverified device while bob has only his "
                        f"signed one {quiet[:3]}")

    # Alice verifies bob; a send to verified, unchanged bob goes out (the good case of the identity warning).
    verify_by_emoji(t, app, signed, identity, alice, mac)
    usk = cross_signing_key(published(alice, alice.user_id), "user_signing", alice.user_id)
    try:
        t.wait("alice's user-signing signature on bob's master key on the server",
               lambda: usk in master_signers(alice, bob.user_id), 60)
        e.expect(True, f"the server lists bob's master key signed by alice's user-signing key {usk}")
    except Fail as failure:
        e.expect(False, f"the server never lists alice's user-signing signature on bob's master key ({failure})")
    after_verify = f"to verified bob {secrets.token_hex(3)}"
    send(app, after_verify)
    got = signed.wait_message(t, room, lambda m: m.get("body") == after_verify and m.get("decrypted"),
                              "bob's laptop (nio) to decrypt the Mac's message to verified bob", timeout=90)
    held_now = [s for s in conversation_texts(app) if any(h in s for h in HELD)]
    e.expect(not held_now, f"good case: a send to verified, unchanged bob is not held: bob's laptop decrypted "
                           f"{got.get('event_id')} and the window shows no paused message {held_now[:2]}")

    # Bob signs in on a device he never signs; the Mac's next message is withheld from it, so the Mac knows it.
    unsigned = host.open(bob, device_name="bob's unsigned phone")
    t.note(f"bob signed in on nio device {unsigned.device_id} and never signed it")
    t.wait("bob's phone (nio) to know the Mac's device",
           lambda: mac in unsigned.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)
    probe = f"after bob's phone {secrets.token_hex(3)}"
    send(app, probe)
    signed.wait_message(t, room, lambda m: m.get("body") == probe and m.get("decrypted"),
                        "bob's laptop to decrypt the Mac's message sent after bob's phone appeared", timeout=90)

    def withheld() -> List[Dict[str, Any]]:
        unsigned.sync()
        with host.lock:
            return [ev["data"] for ev in host.events if ev.get("peer") == unsigned.name and ev["event"] == "to_device"
                    and ev["data"].get("event_type") == "m.room_key.withheld"]
    notices = t.wait("the Mac's m.room_key.withheld at bob's unsigned phone", withheld, 60)
    codes = sorted({n.get("content", {}).get("code") for n in notices})
    e.expect("m.unverified" in codes, f"the Mac withheld the room key from bob's unsigned phone with {codes} "
                                      f"(the room key went only to his signed laptop)")
    try:
        statement = t.wait("the conversation to say bob has a device he has not verified",
                           lambda: [s for s in conversation_texts(app) if WARNING.search(s)], 30)
    except Fail:
        statement = []
    e.expect(bool(statement), "bad case: once the Mac knows bob's unsigned phone (it withheld a key from it), the "
                              f"conversation says it holds a device its owner has not verified: {statement[:2] or 'nothing'}")

    # The message mark: bob's unsigned phone sends.
    bad = f"from bob's unsigned phone {secrets.token_hex(3)}"
    t.wait("bob's phone to have the room", lambda: (unsigned.sync() or True)
           and room in unsigned.call("joined_rooms").get("rooms", []), 60)
    cells_before = warned_cells(app)
    unsigned.call("send_text", room=room, body=bad)
    t.wait("the room list or the conversation to show bob's phone's message",
                    lambda: UNVERIFIED_PREVIEW in room_row(app, name) or steps.shows_anywhere(app, bad), 90)
    preview = t.wait("the room list preview of the phone's message",
                     lambda: (UNVERIFIED_PREVIEW in room_row(app, name) or bad in room_row(app, name)) and room_row(app, name), 30)
    e.expect(UNVERIFIED_PREVIEW in preview, f"bad case: the room list reads “{preview}” for the message from bob's "
                                            f"unsigned phone")
    # The phone's message in the transcript: its row read with its text, or a warned row that was not there before it
    # came (a collapsed message never shows its text). Never a warning row elsewhere, such as the room list's.
    try:
        rows = t.wait("the phone's message in the transcript, marked or with its text",
                      lambda: message_rows(app, bad) or [c for c in warned_cells(app) if c not in cells_before], 30)
    except Fail:
        rows = []
    e.expect(any(WARNING.search(r) for r in rows),
             f"bad case: the message row from bob's unsigned phone is marked as from an unverified device; "
             f"the row reads {rows[-1:] or 'nothing'}")

    # Bob resets his identity; the next send must be held and the new identity not trusted.
    before = {ev["event_id"] for ev in events_of(bob, room, alice.user_id)}
    reset = signed.call("ext_ei_verify_identity", password=bob.password)
    t.check(f"ed25519:{reset['master']}" == cross_signing_key(published(alice, bob.user_id), "master", bob.user_id)
            and reset["master"] != identity["master"],
            f"bob reset his cross-signing identity: the server now publishes master {reset['master'][:8]}… "
            f"in place of {identity['master'][:8]}…")
    marker = f"bob after his reset {secrets.token_hex(3)}"
    signed.call("send_text", room=room, body=marker)
    steps.wait_transcript_shows(t, app, name, marker, timeout=90)
    t.note("the Mac shows bob's message sent after his reset, so its sync passed the identity change")
    risky = f"to changed bob {secrets.token_hex(3)}"
    send(app, risky)
    try:
        warning = t.wait("the Mac's message to be held with a warning",
                         lambda: [s for s in conversation_texts(app) if any(h in s for h in HELD)], 60)
        e.expect(True, f"bad case: the Mac held its message to bob after his identity changed: “{warning[0][:200]}”")
        e.expect(any("identity" in s.lower() for s in warning),
                 "the held message's warning says bob's identity changed (it reads “has a new device”, which is not "
                 "what happened)")
    except Fail as failure:
        e.expect(False, f"bad case: no warning on the Mac's message after bob's identity changed ({failure})")
    leaked = not stays_absent(t, lambda: bool({ev["event_id"] for ev in events_of(bob, room, alice.user_id)} - before), 10)
    signed.sync()
    decrypted = [m for m in signed.messages(room) if m.get("body") == risky]
    e.expect(not leaked and not decrypted,
             f"nothing left the Mac to bob's changed identity: no new event from alice on the server within 10 s of "
             f"the hold, and bob's laptop holds no copy of “{risky}”")
    signers = master_signers(alice, bob.user_id)
    e.expect(usk not in signers, f"the Mac did not silently trust bob's new identity: alice's user-signing key has not "
                                 f"signed his new master key (signatures {sorted(signers)})")

    leaks = scan.leaks([good, after_verify, probe, bad, marker, risky, alice.password])
    e.expect(not leaks, "the app's unified log since launch holds no message text and no password"
             + (f": LEAKED {leaks[:3]}" if leaks else ""))
    e.settle()
