"""D1 and D2: encrypted direct chat both ways, and a new device whose undecryptable message recovers, against
matrix-nio (vodozemac) peers.

The peer helper below (`NioHost`, `NioPeer`) is meant to be copied by other rows that need a matrix-nio peer: it runs
Tests/Peers/nio/peer_host.py in the tools' Python environment and loads the extension folders Tests/Peers/EI (identity,
SAS, secrets) and Tests/Peers/sync (held and released room keys, forwarded keys) onto every peer.
"""

from __future__ import annotations

import json
import os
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

# MARK: matrix-nio peers

PEERS = kit.REPO / "Tests" / "Peers"
NIO_EXTENSIONS = [PEERS / "EI", PEERS / "sync"]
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


# MARK: Window

UNREADABLE = steps.UNREADABLE_WORDS


def unreadable_rows(app: kit.App, room_name: str) -> List[Dict[str, Any]]:
    """Timeline cells whose label says their message cannot be read (yet); a timeline row's label is on its AXCell
    ("bob, 3:25 AM, Unable to decrypt this message")."""
    return [n for n in app.tree() if n["role"] == "AXCell"
            and not (n.get("description") or n.get("title") or "").startswith(room_name)  # the room list's preview
            and any(s in (n.get("description", "") + n.get("title", "")) for s in UNREADABLE)]


def timeline_labels(app: kit.App) -> List[str]:
    """What every cell of the window says (for evidence)."""
    return [(n.get("description") or n.get("title") or "")[:90] for n in app.tree() if n["role"] == "AXCell"]


def open_room_by_name(t: Row, app: kit.App, name: str) -> None:
    steps.wait_shows_anywhere(t, app, name, timeout=60)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)


def send(app: kit.App, text: str) -> None:
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")


def log_leaks(t: Row, pids: List[int], words: List[str]) -> List[str]:
    """The unified log entries of `pids` since the row began that contain any of `words` (the row's own message bodies
    and passwords): none may exist."""
    entries = t.log(" OR ".join(f"processID == {pid}" for pid in pids))
    if not entries:
        raise Fail(f"the unified log holds no entry of {pids} since the row began, so nothing could be checked")
    t.note(f"read {len(entries)} unified log entries of the app for the row's secrets")
    return [f"[{e.get('category')}] {e.get('eventMessage', '')[:160]}" for e in entries
            if any(w in e.get("eventMessage", "") for w in words)]


def what_was_sent(t: Row, app: kit.App, nio: NioPeer, reader: matrix.User, room: str, sender: str, text: str) -> str:
    """The evidence when a peer did not read a message: what the server holds from `sender`, what nio could not
    decrypt, the to-device keys nio received, and the window's line under the message."""
    held = events_of(reader, room, sender)
    with nio.host.lock:
        mine = [e for e in nio.host.events if e.get("peer") == nio.name]
    undecryptable = [e["data"].get("event_id") for e in mine if e["event"] == "undecryptable"]
    to_device = [e["data"].get("event_type") for e in mine if e["event"] == "to_device"]
    shown = [n.get("description") or n.get("title") for n in app.tree() if n["role"] == "AXCell"
             and text in (n.get("description", "") + n.get("title", ""))]
    return (f"the server holds {len(held)} event(s) from {sender}: {[e.get('type') for e in held]}; nio could not "
            f"decrypt {undecryptable}; nio received to-device {to_device}; the window's row: {shown}")


# MARK: Rows


@row("D1", "Encrypted direct chat both ways")
def d1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    nio = NioHost(t).open(bob)
    # Fabric's default sharing policy (owner decision 15, the spec's SHOULD) gives room keys only to cross-signed
    # devices; nio cannot cross-sign, so the EI driver publishes bob's identity and signs his nio device.
    master = nio.call("ext_ei_verify_identity", password=bob.password)["master"]
    t.note(f"bob's nio device {nio.device_id} is cross-signed by his identity (master {master[:8]}…, EI driver)")
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)

    name = f"Secret chat {secrets.token_hex(2)}"
    room = nio.call("create_room", name=name, invite=[alice.user_id], is_direct=True, encrypted=True)["room_id"]
    steps.wait_shows_anywhere(t, app, name, timeout=60)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the Accept button of “{name}”", 30, role="AXButton", exact="Accept")
    app.press("role=AXButton;exact=Accept")
    t.wait(f"alice's membership in “{name}” to be join on the server", lambda: bob.membership(room, alice.user_id) == "join", 30)
    app.wait_for(f"the composer of “{name}”", 30, role="AXTextArea", label="Message")
    algorithm = alice.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.encryption").get("algorithm")
    t.note(f"bob's nio created the direct chat “{name}” with {algorithm}; the window accepted the invitation")

    text = f"from Fabric {secrets.token_hex(4)}"
    send(app, text)
    try:
        got = nio.wait_message(t, room, lambda m: m.get("body") == text, "bob's nio to decrypt the Mac's message")
    except Fail as failure:
        raise Fail(f"{failure}; {what_was_sent(t, app, nio, bob, room, alice.user_id, text)}") from None
    held = next((e for e in events_of(bob, room, alice.user_id) if e.get("event_id") == got.get("event_id")), {})
    t.check(got.get("decrypted") and got.get("sender") == alice.user_id and held.get("type") == "m.room.encrypted"
            and held.get("content", {}).get("algorithm") == "m.megolm.v1.aes-sha2" and text not in json.dumps(held),
            f"Mac -> nio: the server holds {got.get('event_id')} as m.room.encrypted (megolm) with no trace of the text, "
            f"and nio (vodozemac) decrypted it to “{text}” from {alice.user_id}")

    reply = f"from nio {secrets.token_hex(4)}"
    sent = nio.call("send_text", room=room, body=reply)["event_id"]
    kind = next((e.get("type") for e in events_of(alice, room, bob.user_id) if e.get("event_id") == sent), None)
    took = steps.wait_transcript_shows(t, app, name, reply, timeout=60)
    t.check(kind == "m.room.encrypted", f"nio -> Mac: bob's {sent} is m.room.encrypted on the server and the "
                                        f"conversation's transcript shows its text “{reply}” ({took:.1f} s)")
    leaks = log_leaks(t, [app.pid], [text, reply, alice.password])
    t.check(not leaks, "the app's unified log since launch holds neither message text nor alice's password"
            + (f": LEAKED {leaks[:3]}" if leaks else ""))


@row("D2", "A new device joins mid-conversation; an undecryptable message says so and recovers when its key arrives")
def d2(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    host = NioHost(t)
    phone, bobs = host.open(alice, device_name="alice's phone"), host.open(bob)
    name = f"Ongoing {secrets.token_hex(2)}"
    room = bobs.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    phone.call("join", room=room)
    before = f"before the Mac {secrets.token_hex(3)}"
    bobs.call("send_text", room=room, body=before)
    phone.wait_message(t, room, lambda m: m.get("body") == before and m.get("decrypted"),
                       "alice's phone (nio) to decrypt bob's first message")
    t.note(f"alice's phone and bob (both nio) talk in the encrypted “{name}”; the phone decrypted “{before}”")

    app = t.launch(agent=False)
    mac = steps.sign_in(t, app, server, alice)
    open_room_by_name(t, app, name)
    t.wait("bob's nio to know the Mac's device",
           lambda: mac in bobs.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)
    try:
        old = t.wait("the message from before the Mac existed to show as unreadable", lambda: unreadable_rows(app, name), 60)
    except Fail as failure:
        raise Fail(f"{failure}; the timeline's rows say {timeline_labels(app)}") from None
    t.check(not steps.shown_of(app, [before], name),
            f"the window (its read showing “{name}”) does not show the text anywhere: the message from before the Mac "
            f"signed in shows as “{old[0].get('description') or old[0].get('title')}”, "
            f"its text not shown")

    held = f"held key {secrets.token_hex(3)}"
    sent = bobs.call("ext_sync_send_withheld", room=room, count=1, user_id=alice.user_id, device_id=mac,
                     bodies=[held])["sent"][0]
    t.wait("a second unreadable row: the message whose key bob kept from the Mac",
           lambda: len(unreadable_rows(app, name)) > len(old), 60)
    t.check(not steps.shown_of(app, [held], name), f"bob's {sent['event_id']} (its megolm key kept from the Mac) shows "
                                                   f"as unreadable, its text shown nowhere in the window")
    bobs.call("ext_sync_release_held", session_ids=[sent["session_id"]], user_id=alice.user_id, device_id=mac)
    took = steps.wait_transcript_shows(t, app, name, held, timeout=60)
    left = len(unreadable_rows(app, name))
    t.check(left == len(old), f"bob's nio sent the room key to the Mac over Olm; {took:.1f} s later the window shows "
                              f"“{held}” and the row no longer says it cannot be read ({left} unreadable row(s) left, "
                              f"all from before the Mac)")

    # The message from before the Mac existed: a key request to alice's own phone, which forwards the key with nio's
    # m.forwarded_room_key. Reported, not required: the spec lets an unverified new device go without it.
    try:
        answered = phone.call("ext_sync_answer_key_requests", expect=1, timeout=30)["answered"]
        shown = bool(t.wait(f"“{before}” in the transcript", lambda: steps.transcript_shows(app, name, before), 30))
        t.note(f"the Mac asked alice's phone for the old key; the phone forwarded {answered}; the window then shows "
               f"“{before}”: {shown}")
    except Fail as failure:
        t.note(f"the message from before the Mac stays unreadable: no key request from the Mac reached the phone, or "
               f"the forwarded key did not show the text, within 30 s ({str(failure)[:120]})")
    leaks = log_leaks(t, [app.pid], [before, held, alice.password])
    t.check(not leaks, "the app's unified log since launch holds neither message text nor alice's password"
            + (f": LEAKED {leaks[:3]}" if leaks else ""))
