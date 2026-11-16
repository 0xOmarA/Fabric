"""B. Rooms and messages."""

from __future__ import annotations

import secrets
import time

import steps
from kit import Row, row


@row("B1", "An invitation appears; accept; decline", unlocked=True, frames="display")
def b1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    accept_name, decline_name = f"Accept me {secrets.token_hex(2)}", f"Decline me {secrets.token_hex(2)}"
    accept_room = bob.create_room(accept_name, invite=[alice.user_id])
    decline_room = bob.create_room(decline_name, invite=[alice.user_id])
    took = steps.wait_shows_anywhere(t, app, accept_name)
    steps.wait_shows_anywhere(t, app, decline_name)
    t.note(f"both invitations appeared in the room list ({took:.1f} s after the invite)")
    for name, room, button, expected in ((accept_name, accept_room, "Accept", "join"),
                                         (decline_name, decline_room, "Decline", "leave")):
        app.select(f"role=AXCell;label={name}")
        app.wait_for(f"the {button} button of “{name}”", 10, role="AXButton", exact=button)
        app.press(f"role=AXButton;exact={button}")
        t.wait(f"the server to show alice's membership in “{name}” as {expected}",
               lambda: bob.membership(room, alice.user_id) == expected, 15)
        t.note(f"{button} on “{name}”: the server shows alice's membership as {expected}")


@row("B2", "Others' messages appear live", unlocked=True)
def b2(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.open_room(t, app, alice, bob, f"Live room {secrets.token_hex(2)}")
    for index in range(3):
        text = f"live message {index} {secrets.token_hex(3)}"
        bob.send_text(t.room, text)
        took = steps.wait_transcript_shows(t, app, t.room_name, text, timeout=10)
        t.note(f"bob's “{text}” showed in the open conversation's transcript {took:.2f} s after the server accepted it")


@row("B3", "Send text once; it reaches the server", unlocked=True)
def b3(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.open_room(t, app, alice, bob, f"Send room {secrets.token_hex(2)}")
    text = f"sent from Fabric {secrets.token_hex(4)}"
    app.set("role=AXTextArea;label=Message", text)
    started = time.monotonic()
    app.press("role=AXButton;exact=Send")
    found = t.wait("the message on the server", lambda: [m for m in bob.texts(t.room) if m["body"] == text], 15)
    took = time.monotonic() - started
    time.sleep(3)
    copies = [m for m in bob.texts(t.room) if m["body"] == text]
    t.check(len(copies) == 1 and copies[0]["sender"] == alice.user_id,
            f"the server holds “{text}” from {alice.user_id} exactly once ({len(copies)} copies 3 s later), "
            f"event {found[0]['event_id']}, {took:.2f} s after Send")
    t.check(not steps.shows_anywhere(app, text) or all(n.get("value") != text for n in app.tree() if n["role"] == "AXTextArea"),
            "the composer emptied after sending")
