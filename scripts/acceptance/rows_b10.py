"""B10: create a room, a direct chat with a new person and a group chat through the window, each read back on the
server (creation settings, invitations, `m.direct`, encryption against what the composer says), each invitation
received and joined by a matrix-nio peer, and a message each way; then New Message to the same person again, which must
open the existing chat and create nothing. A direct chat starts as a draft: choosing a person in New Message creates
nothing and invites nobody, even with text typed in the draft, and the first message sent creates the one chat, invites
the person and reaches the server encrypted.

The nio peer helper (`NioHost`, `NioPeer`) is a trimmed copy of the one in rows_d1_d2.py: it runs
Tests/Peers/nio/peer_host.py in the tools' Python environment with the EI and sync extensions. Bob and carol publish
a cross-signing identity and sign their nio device (the EI driver's `ext_ei_verify_identity`), as a person with
verification set up has; dave does not. Fabric's default sharing choice is every device of every member
(SharingPolicy.accountDefault = .allDevices since 2026-11-19, 01ad71ae75), so dave's unsigned device gets the key too and
reads the message, with no `m.room_key.withheld`.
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
import nio_peers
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

class NioHost(nio_peers.NioHost):
    """The row's nio peer host (`nio_peers`), every device with the extensions this row loads."""

    def __init__(self, t: Row):
        super().__init__(t, NIO_EXTENSIONS)

    def open(self, user: matrix.User, device_name: str = "nio peer", cross_signed: bool = True) -> "NioPeer":
        """A device of `user` (`nio_peers.NioHost.open`); with `cross_signed`, `user` publishes a cross-signing
        identity that signs this device (the EI driver), and `peer.master` is its master key; without, it is ''."""
        peer = super().open(user, device_name)
        peer.master = (peer.call("ext_ei_verify_identity", password=user.password, timeout=90)["master"]
                       if cross_signed else "")
        return peer




NioPeer = nio_peers.NioPeer




# MARK: The server's view


def display_name(user: matrix.User) -> str:
    """`user`'s display name as the server holds it (their localpart when they have none)."""
    try:
        profile = user.call("GET", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname")
    except matrix.MatrixError:
        return user.localpart
    return profile.get("displayname") or user.localpart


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
    steps.wait_listed(t, app, list_name, timeout=60)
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
    app.in_app_built_menu("role=AXButton;exact=Create", "Group or room", "the rail's Create menu")
    app.wait_for("step 1 of New Group or Room", 30,
                 role="AXTextField", label="e.g. Design Review")
    app.set("role=AXTextField;label=e.g. Design Review", name)
    if topic:
        app.set("role=AXTextField;label=What it's about", topic)
    app.press("role=AXButton;exact=Next")
    app.wait_for("step 2's encryption switch", 20, role="AXCheckBox", label="End-to-end encryption")
    if anyone:
        # Each choice reads its name and then its explanation ("People who ask to join, Anyone can ask to join.",
        # "Anyone, Anyone who finds it can join."), so the choice is the radio whose words begin with its name: a label
        # that only contains "Anyone" chose "People who ask to join" (the lander's probe on develop 836bfe35f6,
        # 1128-023944-7a91).
        anyone = t.wait("the choice Anyone", lambda: next(
            (n for n in app.tree() if n["role"] == "AXRadioButton"
             and (kit.name_of(n) or "").startswith("Anyone,")), None), 20)
        app.press(f"path={anyone['path']}")
        # The address box reads its label's words, "Address", or its example placeholder (FormKit.labelled, DESIGN.md
        # 3.32.3).
        t.wait("the address field Anyone adds", lambda: next(
            (n for n in app.tree() if n["role"] == "AXTextField"
             and ("Address" in (n.get("title"), n.get("description")) or n.get("placeholder") == "e.g. design-review")),
            None), 20)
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
    sheet = t.wait("the New Group or Room sheet in the window's tree",
                   lambda: next((n for n in app.tree() if n["role"] == "AXSheet"), None), 10)
    app.press(f"role=AXButton;exact=Create;within={sheet['path']}")
    review = app.wait_for(f"confirmation before creating “{name}”", 15, role="AXSheet", label=name)
    app.press(f"role=AXButton;exact=Create;within={review['path']}")


def new_message(t: Row, app: kit.App, person: matrix.User) -> str:
    """New Message: the pane it opens over the conversation, then the person's Matrix
    ID typed into its To field with a comma after it, which makes it a chip as typing the comma does. The window then
    shows the conversation with that person under the pane: the existing one, or a draft whose first message creates
    it. Returns what the composer says of itself once it names the person."""
    app.press("role=AXButton;exact=New Message")
    app.wait_for("the New Message pane's To field", 20, role="AXTextField", exact="To")
    app.set("role=AXTextField;exact=To", person.user_id + ",")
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
    send(app, text)
    app.wait_for("confirmation before creating a DM", 15, role="AXSheet", exact="Start this direct message?")
    t.check(not created_since(alice, peer, rooms, invites), "the first Send waits for confirmation before creating or inviting")
    app.press("role=AXButton;exact=Cancel")
    t.wait("Cancel keeps the first message in its composer", lambda: any(
        n["role"] == "AXTextArea" and n.get("value") == text for n in app.tree()), 15)
    t.check(not created_since(alice, peer, rooms, invites), "cancelling the confirmation leaves the server unchanged")
    app.press("role=AXButton;exact=Send")
    app.wait_for("confirmation after sending again", 15, role="AXSheet", exact="Start this direct message?")
    sent = time.monotonic()
    app.press("role=AXButton;exact=Create and Send")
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
    # A direct chat is named by the person's display name as the server holds it ("carol 💕": tuwunel gives a new
    # account's name a suffix), and the conversation header names it so; "carol" alone is only part of that name.
    carol_name = display_name(carol)
    words = open_conversation(t, app, carol_name)
    t.check("not encrypted" not in words, f"the window says of the direct chat: “{words}” (no “not encrypted”)")
    both_ways(t, app, alice, dm, carol_name, [carols], encrypted=True)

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

    # A direct chat with dave, whose device no identity of his signs: the account's default sharing choice is every
    # device of every member (SharingPolicy.accountDefault = .allDevices since 2026-11-19, 01ad71ae75), so his device
    # gets the key and reads the message, and no withheld notice comes.
    text = f"from the Mac to dave {secrets.token_hex(3)}"
    ddm = first_message_creates(t, app, alice, dave, daves, text)
    daves.wait_invited(t, ddm)
    daves.call("join", room=ddm)
    t.wait("dave's join of the direct chat", lambda: alice.membership(ddm, dave.user_id) == "join", 30)
    got = daves.wait_text(t, ddm, text, alice.user_id)
    t.check(bool(got.get("decrypted")) and not daves.withheld(ddm),
            f"Mac -> {dave.user_id} (device not cross-signed): under the default sharing choice (every device) nio read "
            f"the Mac's message “{text}” decrypted ({got['event_id']}, from {got['read_from']}) and got no "
            f"m.room_key.withheld for the chat")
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


@row("B61", "A confirmed DM started inside a space opens and is listed", unlocked=True)
def confirmed_dm_from_space(t: Row) -> None:
    from rows_activity_inbox import capture
    from rows_b14_b15_c4 import place, rail_tile, space

    server = t.server()
    alice, bob, carol = [server.register(name) for name in ("alice", "bob", "carol")]
    root = space(bob, "Project space")
    child = bob.create_room("Project channel", invite=[alice.user_id])
    place(bob, root, child)
    alice.join(root)
    alice.join(child)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tile = t.wait("the Project space tile", lambda: rail_tile(app, "Project space"), 25)
    app.press(f"path={tile['path']}")
    steps.wait_listed(t, app, "Project channel")
    before = joined_rooms(alice)

    new_message(t, app, carol)
    text = "Hello from the project space"
    send(app, text)
    app.wait_for("the confirmation for Carol's direct message", 15, role="AXSheet", exact="Start this direct message?")
    t.check(joined_rooms(alice) == before, "the draft and its first Send have created nothing on the server")
    capture(app, "new-dm-confirmation")
    app.press("role=AXButton;exact=Create and Send")

    room = new_room(t, alice, before, "the confirmed direct message")
    name = display_name(carol)
    steps.wait_open(t, app, name, 25)
    steps.wait_listed(t, app, name, 20)
    steps.wait_transcript_shows(t, app, name, text, 20)
    capture(app, "new-dm-listed")
    t.wait("Carol's membership to be invited", lambda: alice.membership(room, carol.user_id) == "invite", 15)

    app.quit()
    t.new_root()
    recipient = t.launch(agent=False)
    steps.sign_in(t, recipient, server, carol)
    sender = display_name(alice)
    steps.wait_listed(t, recipient, sender, 25)
    recipient.select(f"role=AXCell;label={sender}")
    recipient.wait_for("Alice's invitation in Carol's window", 15, role="AXButton", exact="Accept")
    recipient.wait_for("the inviter's details", 15, role="AXButton", label="Block")
    capture(recipient, "new-dm-recipient-invite")
    recipient.press("role=AXButton;exact=Accept")
    t.wait("Carol accepted the DM invitation", lambda: alice.membership(room, carol.user_id) == "join", 20)
    steps.wait_open(t, recipient, sender, 25)
    steps.wait_listed(t, recipient, sender, 20)


@row("B62", "New Message to several people confirms and lists the group", unlocked=True)
def confirmed_group_from_dms(t: Row) -> None:
    from rows_activity_inbox import capture

    server = t.server()
    alice, bob, carol = [server.register(name) for name in ("alice", "bob", "carol")]
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    app.press("role=AXRadioButton;label=DMs")
    app.wait_for("the DMs sidebar", 15, role="AXTextField", label="Find a DM")
    before = joined_rooms(alice)

    app.press("role=AXButton;exact=New Message")
    app.wait_for("the recipient field", 15, role="AXTextField", exact="To")
    for recipient in (bob, carol):
        app.set("role=AXTextField;exact=To", recipient.user_id + ",")
        app.wait_for(f"the recipient chip for {recipient.localpart}", 15, role="AXPopUpButton", label=recipient.localpart)
    t.wait("a composer for the two recipients", lambda: all(
        person.localpart in composer_words(app).casefold() for person in (bob, carol)), 20)
    text = "Hello to both of you"
    send(app, text)
    app.wait_for("confirmation before creating the group", 15, role="AXSheet", exact="Start this group chat?")
    t.check(joined_rooms(alice) == before, "nothing was created while the group confirmation was showing")
    capture(app, "new-group-confirmation")
    app.press("role=AXButton;exact=Create and Send")

    room = new_room(t, alice, before, "the confirmed group")
    t.wait("both people invited to the same group", lambda: all(
        alice.membership(room, recipient.user_id) == "invite" for recipient in (bob, carol)), 20)
    t.wait("the group in the conversation sidebar", lambda: next(
        (node for node in app.tree() if node["role"] == "AXCell"
         and all(person.localpart in kit.name_of(node).casefold() for person in (bob, carol))), None), 25)
    steps.wait_shows_anywhere(t, app, text, 20)
    capture(app, "new-group-listed")
