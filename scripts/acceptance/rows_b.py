"""B. Rooms and messages."""

from __future__ import annotations

import secrets
import time

import steps
from kit import Row, row
from rows_b14_b15_c4 import place, rail_tile, space


@row("B1", "Invitations appear in a space; accepting opens the joined channel; decline", unlocked=True, frames="display")
def b1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    space_name, child_name = "Project space", "Existing project channel"
    root = space(bob, space_name)
    child = bob.create_room(child_name, invite=[alice.user_id])
    place(bob, root, child)
    alice.join(root)
    alice.join(child)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tile = t.wait("the project space tile", lambda: rail_tile(app, space_name), 30)
    app.press(f"path={tile['path']}")
    steps.wait_listed(t, app, child_name, 20)
    accept_name, decline_name = "Channel to join", "Channel to decline"
    accept_room = bob.create_room(accept_name, invite=[alice.user_id])
    decline_room = bob.create_room(decline_name, invite=[alice.user_id])
    steps.wait_listed(t, app, accept_name, 20)
    steps.wait_listed(t, app, decline_name, 20)
    app.wait_for("a visible Invitations section in the selected space", 10, role="AXDisclosureTriangle", label="Invitations")
    for name, room, button, expected in ((accept_name, accept_room, "Accept", "join"),
                                         (decline_name, decline_room, "Decline", "leave")):
        app.select(f"role=AXCell;label={name}")
        app.wait_for(f"the {button} button of “{name}”", 10, role="AXButton", exact=button)
        app.press(f"role=AXButton;exact={button}")
        t.wait(f"the server to show alice's membership in “{name}” as {expected}",
               lambda: bob.membership(room, alice.user_id) == expected, 15)
        t.note(f"{button} on “{name}”: the server shows alice's membership as {expected}")
        if expected == "join":
            steps.wait_open(t, app, name, 20)
            steps.wait_listed(t, app, name, 20)
            app.set("role=AXTextArea;label=Message", "I joined the channel.")
            app.press("role=AXButton;exact=Send")
            t.wait("a message sent from the joined conversation",
                   lambda: any(message["body"] == "I joined the channel." for message in bob.texts(room)), 15)
        else:
            t.wait("the declined invitation to disappear",
                   lambda: not app.find(role="AXCell", label=decline_name), 20)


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
