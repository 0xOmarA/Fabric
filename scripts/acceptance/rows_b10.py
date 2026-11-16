"""B10: create a room, a direct chat with a new person and a group chat through the window, each read back on the
server (creation settings, invitations, `m.direct`, encryption against what the composer says), each invitation
received and joined by a matrix-nio peer, and a message each way; then New Message to the same person again, which must
open the existing chat and create nothing. A direct chat starts as a draft: choosing a person in New Message creates
nothing and invites nobody, even with text typed in the draft, and the first message sent creates the one chat, invites
the person and reaches the server encrypted.

The nio peer helper (`NioHost`, `NioPeer`) is a trimmed copy of the one in rows_d1_d2.py: it runs
Tests/Peers/nio/peer_host.py in the tools' Python environment with the EI and sync extensions. Fabric's default
sharing choice ("Devices their owners verified", owner decision 15, the spec's SHOULD) gives room keys only to devices
their owner cross-signed, so bob and carol publish a cross-signing identity and sign their nio device (the EI driver's
`ext_ei_verify_identity`), as a person with verification set up has; dave does not, and his part checks the other way
round: his device gets `m.room_key.withheld` with `m.unverified` and never the key.
"""

from __future__ import annotations

import json
import os
import secrets
import subprocess
import threading
import time
from typing import Any, Dict, List, Optional, Set

import kit
import matrix
import steps
from kit import Fail, Row, row

# MARK: matrix-nio peers

PEERS = kit.REPO / "Tests" / "Peers"
NIO_EXTENSIONS = [PEERS / "EI", PEERS / "sync"]
NIO_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"
MEGOLM = "m.megolm.v1.aes-sha2"
# Why a form may not open: the File items reach the window's menu router only through the key or main window, which an
# app the runner launched in the background does not have (.build/acceptance-defects/b10.md, 1).
NOT_FRONTMOST = " (the menu item answered ok; see b10.md 1: window commands find no target while the app is not active)"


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

    def open(self, user: matrix.User, cross_signed: bool = True) -> "NioPeer":
        """A nio peer signed in with `user`'s password as a new device of its own, its keys uploaded; with
        `cross_signed`, `user` publishes a cross-signing identity that signs this device (the EI driver)."""
        self.count += 1
        peer = NioPeer(self, f"p{self.count}", user)
        self.request({"peer": peer.name, "cmd": "open_peer",
                      "args": {"extensions": [str(e) for e in NIO_EXTENSIONS]}}, 60)
        peer.device_id = peer.call("login", homeserver=user.base, user_id=user.user_id, password=user.password,
                                   device_name="nio peer")["device_id"]
        peer.sync()
        peer.call("ext_ei_verify_drain")  # the EI driver captures to-device events from its first call on
        if cross_signed:
            peer.master = peer.call("ext_ei_verify_identity", password=user.password)["master"]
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
    """One nio device, synced only by the row (`sync`), never by nio's own loop."""

    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host, self.name, self.user, self.user_id = host, name, user, user.user_id
        self.device_id = ""
        self.master = ""
        self.invited: Set[str] = set()

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.host.request({"peer": self.name, "cmd": command, "args": args}, timeout)

    def sync(self) -> Dict[str, Any]:
        answer = self.call("sync_once", timeout_ms=0)
        self.invited.update(answer.get("invited", []))
        return answer

    def messages(self, room: str) -> List[Dict[str, Any]]:
        with self.host.lock:
            return [e["data"] for e in self.host.events if e.get("peer") == self.name and e["event"] == "room_message"
                    and e["data"].get("room_id") == room]

    def undecryptable(self, room: str) -> List[Dict[str, Any]]:
        """The Megolm events of `room` nio could not decrypt, as nio reported them."""
        with self.host.lock:
            return [e["data"] for e in self.host.events if e.get("peer") == self.name and e["event"] == "undecryptable"
                    and e["data"].get("room_id") == room]

    def withheld(self, room: str) -> List[Dict[str, Any]]:
        """The contents of the `m.room_key.withheld` notices for `room` nio received."""
        with self.host.lock:
            return [e["data"].get("content", {}) for e in self.host.events if e.get("peer") == self.name
                    and e["event"] == "to_device" and e["data"].get("event_type") == "m.room_key.withheld"
                    and e["data"].get("content", {}).get("room_id") == room]

    def history(self, room: str) -> List[Dict[str, Any]]:
        """The room's latest events read backwards (`/messages` from the latest sync), as a client reads a conversation
        it opens: a message sent before this device joined may be in no sync of it (tuwunel starts a newly joined room's
        timeline at the client's `since`). nio decrypts what it can with the keys it holds."""
        return self.call("room_messages", room=room, limit=50).get("events", [])

    def received_messages(self, room: str) -> List[Dict[str, Any]]:
        """Every message of `room` this device read, from its sync or from the room's history."""
        synced = self.messages(room)
        seen = {m.get("event_id") for m in synced}
        return synced + [e for e in self.history(room) if e.get("body") is not None and e.get("event_id") not in seen]

    def received_undecryptable(self, room: str) -> List[Dict[str, Any]]:
        """The Megolm events of `room` this device could not decrypt, from its sync or from the room's history."""
        synced = self.undecryptable(room)
        seen = {e.get("event_id") for e in synced}
        return synced + [e for e in self.history(room) if e.get("type") == "m.room.encrypted" and not e.get("decrypted")
                         and e.get("event_id") not in seen]

    def wait_invited(self, t: Row, room: str) -> None:
        t.wait(f"{self.user_id}'s nio to receive the invitation to {room} in its sync",
               lambda: room in self.invited or (self.sync() is not None and room in self.invited), 60, interval=0.5)

    def wait_text(self, t: Row, room: str, text: str, sender: str) -> Dict[str, Any]:
        """The message `text` from `sender` in `room` as this device reads it: from its sync, or else from the room's
        history read backwards (`/messages` from the latest sync), as a client does when it opens a conversation. A room
        joined after the message was sent may carry only state in the join's sync: tuwunel starts a newly joined room's
        timeline at the client's `since`, so a message sent before the join (readable to the member under `shared`
        history) is reached only by paging back. nio decrypts the paged events with the keys it holds. The answer's
        `read_from` says which."""
        def matching(events: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
            return next((m for m in events if m.get("body") == text and m.get("sender") == sender), None)

        def found() -> Optional[Dict[str, Any]]:
            self.sync()
            synced = matching(self.messages(room))
            if synced is not None:
                return {**synced, "read_from": "its sync"}
            history = matching(self.call("room_messages", room=room, limit=50).get("events", []))
            if history is not None:
                return {**history, "read_from": "the room's history, paged back"}
            return None
        return t.wait(f"{self.user_id}'s nio to read “{text}”", found, 60, interval=0.5)


# MARK: The server's view


def joined_rooms(user: matrix.User) -> Set[str]:
    return set(user.call("GET", "/_matrix/client/v3/joined_rooms").get("joined_rooms", []))


def room_state(user: matrix.User, room: str) -> Dict[tuple, Dict[str, Any]]:
    """The room's current state as (type, state_key) -> event."""
    events = user.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state")
    if isinstance(events, dict):
        events = events.get("chunk", [])
    return {(e["type"], e.get("state_key", "")): e for e in events}


def content(state: Dict[tuple, Dict[str, Any]], kind: str, key: str = "") -> Dict[str, Any]:
    return state.get((kind, key), {}).get("content", {})


def direct_chats(user: matrix.User) -> Dict[str, List[str]]:
    try:
        return user.call("GET", f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/account_data/m.direct")
    except matrix.MatrixError as error:
        if error.status == 404:
            return {}
        raise


def held_event(user: matrix.User, room: str, event_id: str) -> Dict[str, Any]:
    return user.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/event/{matrix.quote(event_id)}")


def new_room(t: Row, user: matrix.User, before: Set[str], what: str, timeout: float = 60) -> str:
    """The one room `user` joined since `before`; fails when none appears, or more than one. (A second room made by the
    same press later than this is caught by the row's last check, which counts every room.)"""
    found = t.wait(what, lambda: joined_rooms(user) - before, timeout)
    if len(found) != 1:
        raise Fail(f"{what}: the server shows {len(found)} new rooms, not one: {sorted(found)}")
    return next(iter(found))


# MARK: The window


def composer_words(app: kit.App) -> str:
    """What the open conversation's composer says of itself (its placeholder names the conversation and ends
    “not encrypted” in a room without encryption)."""
    for node in app.tree():
        if node["role"] == "AXTextArea" and "message" in " ".join(
                node.get(k, "") for k in ("title", "description", "placeholder")).lower():
            return " | ".join(node.get(k) for k in ("description", "title", "placeholder") if node.get(k))
    return ""


def open_conversation(t: Row, app: kit.App, list_name: str) -> str:
    steps.wait_shows_anywhere(t, app, list_name, timeout=60)
    app.select(f"role=AXCell;label={list_name}")
    return t.wait(f"the composer of “{list_name}”", lambda: list_name in composer_words(app) and composer_words(app), 30)


def send(app: kit.App, text: str) -> None:
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")


def toggle_value(app: kit.App, label: str) -> Optional[str]:
    node = app.find(role="AXCheckBox", label=label)
    return None if node is None else node.get("value")


def new_group_or_room(t: Row, app: kit.App, name: str, topic: str, anyone: bool, encrypted: bool,
                      people: List[str]) -> None:
    """File › New Group or Room…: step 1 name and topic, step 2 the join rule and the encryption switch, step 3 people,
    then Create; every field set through Accessibility."""
    app.menu("File/New Group or Room…")
    app.wait_for(f"step 1 of New group or room after File › New Group or Room…{NOT_FRONTMOST}", 30,
                 role="AXTextField", label="e.g. Design Review")
    app.set("role=AXTextField;label=e.g. Design Review", name)
    if topic:
        app.set("role=AXTextField;label=What it's about", topic)
    app.press("role=AXButton;exact=Next")
    app.wait_for("step 2's encryption switch", 20, role="AXCheckBox", label="End-to-end encryption")
    if anyone:
        app.press("role=AXRadioButton;label=Anyone")
        app.wait_for("the address field Anyone adds", 20, role="AXTextField", label="e.g. design-review")
    shown = toggle_value(app, "End-to-end encryption")
    if (shown == "1") != encrypted:
        app.press("role=AXCheckBox;label=End-to-end encryption")
        t.wait("the encryption switch to follow the press",
               lambda: (toggle_value(app, "End-to-end encryption") == "1") == encrypted, 10)
    t.note(f"“{name}”: Who can join {'Anyone' if anyone else 'Only invited people'}; the encryption switch read "
           f"{shown} when the step opened and {toggle_value(app, 'End-to-end encryption')} when Next was pressed")
    app.press("role=AXButton;exact=Next")
    app.wait_for("step 3's people field", 20, role="AXTextField", label="Name or Matrix ID")
    app.set("role=AXTextField;label=Name or Matrix ID", ", ".join(people))
    # The workspace rail has a Create button of its own, first in the window's tree; AppKit refuses a press on it
    # while the sheet is up (AXError -25204). Press the sheet's.
    sheet = t.wait("the New group or room sheet in the window's tree",
                   lambda: next((n for n in app.tree() if n["role"] == "AXSheet"), None), 10)
    app.press(f"role=AXButton;exact=Create;within={sheet['path']}")


def new_message(t: Row, app: kit.App, person: matrix.User) -> str:
    """File › New Message: the pane it opens over the conversation (an AXGroup “New Message”), then the person's Matrix
    ID typed into its To field with a comma after it, which makes it a chip as typing the comma does. The window then
    shows the conversation with that person under the pane: the existing one, or a draft whose first message creates
    it. Returns what the composer says of itself once it names the person."""
    app.menu("File/New Message")
    pane = t.wait(f"the New Message pane after File › New Message{NOT_FRONTMOST}", lambda: next(
        (n for n in app.tree() if n["role"] == "AXGroup" and n.get("description") == "New Message"), None), 30)
    field = f"role=AXTextField;label=Name or Matrix ID;within={pane['path']}"
    app.wait_for("the New Message pane's To field", 20, role="AXTextField", label="Name or Matrix ID",
                 within=pane["path"])
    app.set(field, person.user_id + ",")
    return t.wait(f"a composer naming {person.localpart} under New Message",
                  lambda: person.localpart in composer_words(app).lower() and composer_words(app), 30)


def created_since(alice: matrix.User, peer: "NioPeer", rooms: Set[str], invites: Set[str]) -> Optional[Set[str]]:
    """Rooms alice joined since `rooms`, or invitations `peer`'s sync shows since `invites`; None while there are none."""
    joined = joined_rooms(alice) - rooms
    if joined:
        return joined
    peer.sync()
    return (set(peer.invited) - invites) or None


def first_message_creates(t: Row, app: kit.App, alice: matrix.User, person: matrix.User, peer: "NioPeer",
                          text: str) -> str:
    """New Message to `person`, with whom alice has no chat: the draft creates nothing and invites nobody, with text
    typed in it and left unsent for 10 s; then `text` sent from it creates exactly one room, which the function
    returns, holding `text` as alice's first message, encrypted on the server."""
    peer.sync()
    rooms, invites, direct = joined_rooms(alice), set(peer.invited), direct_chats(alice)
    words = new_message(t, app, person)
    app.set("role=AXTextArea;label=Message", f"typed, not sent {secrets.token_hex(3)}")
    early = None
    try:
        early = t.wait("a room or an invitation before the first message",
                       lambda: created_since(alice, peer, rooms, invites), 10)
    except Fail:
        pass
    t.check(not early and direct_chats(alice) == direct,
            f"New Message to {person.user_id} opened a draft (composer: “{words}”); with text typed in it and not sent, "
            f"in 10 s the server shows " + (f"{early}, made before any message" if early else
                                           f"no new room, no invitation to {person.localpart} and m.direct unchanged"))
    sent = time.monotonic()
    send(app, text)
    room = new_room(t, alice, rooms, f"the chat with {person.localpart} on the server after the first message")
    t.note(f"the first message created {room} {time.monotonic() - sent:.1f} s after Send")
    held = t.wait(f"alice's first message in the chat with {person.localpart} on the server", lambda: [
        e for e in alice.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?dir=b&limit=50")["chunk"]
        if e.get("sender") == alice.user_id and e.get("type") in ("m.room.encrypted", "m.room.message")] or None, 30)
    t.check(all(e["type"] == "m.room.encrypted" for e in held) and len(held) == 1,
            f"the server holds alice's first message in {room} as {[e['type'] for e in held]} ({held[0]['event_id']}): "
            f"encrypted, and no clear message of hers")
    try:
        t.wait("a second room after the first message", lambda: joined_rooms(alice) - rooms - {room} or None, 5)
        raise Fail(f"the first message to {person.user_id} made more than one room: {sorted(joined_rooms(alice) - rooms)}")
    except Fail as failure:
        if "more than one room" in str(failure):
            raise
    return room


def both_ways(t: Row, app: kit.App, mac: matrix.User, room: str, list_name: str, peers: List[NioPeer],
              encrypted: bool) -> None:
    """The Mac sends one message that every peer reads (decrypted where the room is encrypted, and held by the server
    as the kind the room calls for); then each peer sends one that the window shows."""
    open_conversation(t, app, list_name)
    text = f"from the Mac in {list_name} {secrets.token_hex(3)}"
    send(app, text)
    for peer in peers:
        got = peer.wait_text(t, room, text, mac.user_id)
        kind = held_event(peer.user, room, got["event_id"]).get("type")
        expected = "m.room.encrypted" if encrypted else "m.room.message"
        t.check(kind == expected and bool(got.get("decrypted")) == encrypted,
                f"Mac -> {peer.user_id}: nio read “{text}” (decrypted: {got.get('decrypted')}); the server holds "
                f"{got['event_id']} as {kind}")
    for peer in peers:
        reply = f"from {peer.user.localpart} in {list_name} {secrets.token_hex(3)}"
        sent = peer.call("send_text", room=room, body=reply)["event_id"]
        took = steps.wait_transcript_shows(t, app, list_name, reply, timeout=60)
        t.note(f"{peer.user_id} -> Mac: {sent} shows in the transcript of “{list_name}” as “{reply}” ({took:.1f} s)")


# MARK: The row


@row("B10", "Create a room, a direct chat with a new person, a group chat", unlocked=True)
def b10(t: Row) -> None:
    server = t.server()
    alice, bob, carol, dave = server.register("alice"), server.register("bob"), server.register("carol"), server.register("dave")
    host = NioHost(t)
    bobs, carols = host.open(bob), host.open(carol)
    daves = host.open(dave, cross_signed=False)
    t.note(f"bob's and carol's nio devices are signed by their own cross-signing identities (masters "
           f"{bobs.master[:8]}…, {carols.master[:8]}…); dave's nio device is signed by none")
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    suffix = secrets.token_hex(2)

    # A room anyone can join, encryption switched off, bob invited.
    name, topic = f"Plans {suffix}", f"Weekly planning {suffix}"
    before = joined_rooms(alice)
    new_group_or_room(t, app, name, topic, anyone=True, encrypted=False, people=[bob.user_id])
    room = new_room(t, alice, before, f"the room “{name}” on the server")
    # The room is listed as alice's as soon as the server made it; the invitation the same request carries can land a
    # moment later, so its member event is waited for before the state is judged (it stays a failure if it never comes).
    try:
        t.wait(f"bob's member event in “{name}”", lambda: content(room_state(alice, room), "m.room.member", bob.user_id), 15)
    except Fail:
        pass
    state = room_state(alice, room)
    alias = f"#plans-{suffix}:localhost"
    held = {
        "created by alice": state[("m.room.create", "")]["sender"] == alice.user_id,
        f"name {content(state, 'm.room.name').get('name')!r}": content(state, "m.room.name").get("name") == name,
        f"topic {content(state, 'm.room.topic').get('topic')!r}": content(state, "m.room.topic").get("topic") == topic,
        f"join rule {content(state, 'm.room.join_rules').get('join_rule')!r}":
            content(state, "m.room.join_rules").get("join_rule") == "public",
        f"address {content(state, 'm.room.canonical_alias').get('alias')!r}":
            content(state, "m.room.canonical_alias").get("alias") == alias,
        f"m.room.encryption {content(state, 'm.room.encryption') or 'absent'}": ("m.room.encryption", "") not in state,
        f"bob {content(state, 'm.room.member', bob.user_id).get('membership')!r}":
            content(state, "m.room.member", bob.user_id).get("membership") == "invite",
        f"bob is_direct {content(state, 'm.room.member', bob.user_id).get('is_direct')!r}":
            not content(state, "m.room.member", bob.user_id).get("is_direct"),
        "not in alice's m.direct": room not in sum(direct_chats(alice).values(), []),
    }
    t.check(all(held.values()),
            f"“{name}” ({room}) on the server: created by alice, name and topic as typed, join rule public, address "
            f"{alias}, no m.room.encryption (the switch was off), bob invited and not as direct, not in alice's m.direct"
            + ("" if all(held.values()) else f"; NOT HELD: {[k for k, v in held.items() if not v]}"))
    words = open_conversation(t, app, name)
    t.check("not encrypted" in words, f"the window says of “{name}”: “{words}”, which says it is not encrypted")
    bobs.wait_invited(t, room)
    bobs.call("join", room=alias)
    t.wait(f"bob's join of “{name}” through its address", lambda: alice.membership(room, bob.user_id) == "join", 30)
    t.note(f"bob's nio received the invitation in its sync and joined through {alias}")
    both_ways(t, app, alice, room, name, [bobs], encrypted=False)

    # A direct chat with carol, who shares nothing with alice yet: a draft until the first message.
    first = f"first to carol {secrets.token_hex(3)}"
    dm = first_message_creates(t, app, alice, carol, carols, first)
    state = room_state(alice, dm)
    invite = content(state, "m.room.member", carol.user_id)
    t.check(state[("m.room.create", "")]["sender"] == alice.user_id
            and invite.get("membership") == "invite" and invite.get("is_direct") is True
            and content(state, "m.room.encryption").get("algorithm") == MEGOLM
            and content(state, "m.room.join_rules").get("join_rule") == "invite",
            f"the direct chat {dm} on the server: created by alice, carol invited with is_direct true, "
            f"m.room.encryption {MEGOLM}, join rule invite")
    t.wait("alice's m.direct to list the chat under carol", lambda: dm in direct_chats(alice).get(carol.user_id, []), 30)
    t.note(f"alice's m.direct account data: {json.dumps(direct_chats(alice))}")
    carols.wait_invited(t, dm)
    carols.call("join", room=dm)
    t.wait("carol's join of the direct chat", lambda: alice.membership(dm, carol.user_id) == "join", 30)
    got = carols.wait_text(t, dm, first, alice.user_id)
    t.check(bool(got.get("decrypted")), f"carol's nio, after joining, read the first message “{first}” decrypted "
                                        f"({got['event_id']}), from {got['read_from']}")
    words = open_conversation(t, app, "carol")
    t.check("not encrypted" not in words, f"the window says of the direct chat: “{words}” (no “not encrypted”)")
    both_ways(t, app, alice, dm, "carol", [carols], encrypted=True)

    # A group chat with bob and carol, encryption left on.
    group = f"Group {suffix}"
    before = joined_rooms(alice)
    new_group_or_room(t, app, group, "", anyone=False, encrypted=True, people=[bob.user_id, carol.user_id])
    gid = new_room(t, alice, before, f"the group “{group}” on the server")
    state = room_state(alice, gid)
    t.check(state[("m.room.create", "")]["sender"] == alice.user_id
            and content(state, "m.room.name").get("name") == group
            and content(state, "m.room.join_rules").get("join_rule") == "invite"
            and content(state, "m.room.encryption").get("algorithm") == MEGOLM
            and all(content(state, "m.room.member", p).get("membership") == "invite" for p in (bob.user_id, carol.user_id))
            and gid not in sum(direct_chats(alice).values(), []),
            f"“{group}” ({gid}) on the server: created by alice, join rule invite, m.room.encryption {MEGOLM}, bob and "
            f"carol invited, not in alice's m.direct")
    for peer in (bobs, carols):
        peer.wait_invited(t, gid)
        peer.call("join", room=gid)
    t.wait("bob's and carol's joins of the group",
           lambda: set(alice.joined_members(gid)) == {alice.user_id, bob.user_id, carol.user_id}, 30)
    words = open_conversation(t, app, group)
    t.check("not encrypted" not in words, f"the window says of “{group}”: “{words}” (no “not encrypted”)")
    both_ways(t, app, alice, gid, group, [bobs, carols], encrypted=True)

    # A direct chat with dave, whose device no identity of his signs: under the default sharing choice it gets no key.
    text = f"from the Mac to dave {secrets.token_hex(3)}"
    ddm = first_message_creates(t, app, alice, dave, daves, text)
    daves.wait_invited(t, ddm)
    daves.call("join", room=ddm)
    t.wait("dave's join of the direct chat", lambda: alice.membership(ddm, dave.user_id) == "join", 30)
    notice = t.wait("dave's nio to receive a withheld notice for the chat's room key",
                    lambda: (daves.sync() is not None and daves.withheld(ddm)) or None, 60, interval=0.5)[0]
    locked = t.wait("dave's nio to receive the Mac's message, which it cannot decrypt",
                    lambda: (daves.sync() is not None and daves.received_undecryptable(ddm)) or None, 60, interval=0.5)[0]
    session = locked.get("source", {}).get("content", {}).get("session_id")
    t.check(notice.get("code") == "m.unverified" and notice.get("session_id") == session
            and not any(m.get("body") == text for m in daves.received_messages(ddm)),
            f"Mac -> {dave.user_id} (device not cross-signed): nio got m.room_key.withheld with code "
            f"“{notice.get('code')}” for session {session}, the session of the Mac's message {locked.get('event_id')}, "
            f"and never its text")
    cell = next((n for n in app.tree() if n["role"] == "AXCell" and text in (n.get("title", "") + n.get("description", ""))), None)
    shown = [] if cell is None else [f"{n['role']} “{n.get('description') or n.get('title') or n.get('value') or ''}”"
                                     for n in app.tree() if n["path"].startswith(cell["path"])]
    t.note(f"what the Mac's window shows on that message (its cell and every element in it): {shown}")

    # New Message to carol again: the existing chat opens and nothing is created.
    rooms_before, invites_before = joined_rooms(alice), set(carols.invited)
    direct_before = direct_chats(alice)
    open_conversation(t, app, group)
    shown = new_message(t, app, carol)
    created = None
    try:
        created = t.wait("a second room", lambda: (joined_rooms(alice) - rooms_before)
                         or (carols.sync() is not None and set(carols.invited) - invites_before), 20)
    except Fail:
        pass
    t.check(not created and direct_chats(alice) == direct_before,
            f"New Message to carol again: the window opened the existing chat (composer: “{shown}”); in the 20 s "
            f"after, the server shows " + (f"a new room or invitation {created}" if created else
                                           "no new room, no new invitation to carol and m.direct unchanged"))
    everything = joined_rooms(alice)
    t.check(everything == {room, dm, gid, ddm}, f"alice is in exactly the four rooms the window created, no more: "
                                           f"{sorted(everything)}")
