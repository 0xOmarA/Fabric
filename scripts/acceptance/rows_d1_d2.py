"""D1 and D2: encrypted direct chat both ways, and a new device whose undecryptable message recovers, against
matrix-nio (vodozemac) peers.

The peers are the rows' one other client (`nio_peers`), with the extension folders Tests/Peers/EI (identity, SAS,
secrets) and Tests/Peers/sync (held and released room keys, forwarded keys) loaded onto every device. No row copies it.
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
import nio_peers
import matrix
import steps
from kit import Fail, Row, row

# MARK: matrix-nio peers

PEERS = kit.REPO / "Tests" / "Peers"
NIO_EXTENSIONS = [PEERS / "EI", PEERS / "sync"]
NIO_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"


class NioHost(nio_peers.NioHost):
    """The row's nio peer host (`nio_peers`), every device with the extensions this row loads."""

    def __init__(self, t: Row):
        super().__init__(t, NIO_EXTENSIONS)




NioPeer = nio_peers.NioPeer




def inviter_name(user: matrix.User) -> str:
    """The name a direct-chat invitation from `user` is listed under: since invitation-says-who (ce2fd95a4) such an
    invitation is named after its inviter, the other party, whatever room name its state carries (hostile-input A6), by
    the inviter's display name (tuwunel gives a new account one with a suffix, "bob 💕"), else their localpart. Once
    accepted, the chat is named by its room name again."""
    try:
        profile = user.call("GET", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname")
    except matrix.MatrixError:
        return user.localpart
    return profile.get("displayname") or user.localpart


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
    scan = kit.LeakScan(t)
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)

    name = f"Secret chat {secrets.token_hex(2)}"
    room = nio.call("create_room", name=name, invite=[alice.user_id], is_direct=True, encrypted=True)["room_id"]
    inviter = inviter_name(bob)
    t.wait(f"the invitation to “{name}” in the conversation list, named after its inviter “{inviter}”",
           lambda: app.find(role="AXCell", label=inviter), 60)
    app.select(f"role=AXCell;label={inviter}")
    app.wait_for(f"the Accept button of the invitation from “{inviter}”", 30, role="AXButton", exact="Accept")
    app.press("role=AXButton;exact=Accept")
    t.wait(f"alice's membership in “{name}” to be join on the server", lambda: bob.membership(room, alice.user_id) == "join", 30)
    app.wait_for(f"the composer of “{name}”", 30, role="AXTextArea", label="Message")
    algorithm = alice.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.encryption").get("algorithm")
    t.note(f"bob's nio created the direct chat “{name}” with {algorithm}; the window listed the invitation as "
           f"“{inviter}” and accepted it")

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
    leaks = scan.leaks([text, reply, alice.password])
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

    scan = kit.LeakScan(t)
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
    leaks = scan.leaks([before, held, alice.password])
    t.check(not leaks, "the app's unified log since launch holds neither message text nor alice's password"
            + (f": LEAKED {leaks[:3]}" if leaks else ""))
