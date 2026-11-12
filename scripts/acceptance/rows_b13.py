"""B13. Leave and forget a room; follow a room upgrade."""

from __future__ import annotations

import json
import secrets
import time
import urllib.parse
from typing import Any, Dict, List, Optional

import matrix
import steps
from kit import App, Row, row


def member_event(viewer: matrix.User, room: str, user_id: str) -> Optional[Dict[str, Any]]:
    """`user_id`'s current member event in `room` as `viewer` reads the room's state (with its sender)."""
    for event in viewer.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state"):
        if event.get("type") == "m.room.member" and event.get("state_key") == user_id:
            return event
    return None


def left_rooms(user: matrix.User) -> Dict[str, Any]:
    """The rooms the server returns to `user` as left, in an initial sync that asks for them (`include_leave`)."""
    wanted = urllib.parse.quote(json.dumps({"room": {"include_leave": True, "timeline": {"limit": 1}}}))
    return user.call("GET", f"/_matrix/client/v3/sync?filter={wanted}&timeout=0").get("rooms", {}).get("leave", {})


def history_readable(user: matrix.User, room: str) -> bool:
    try:
        user.messages(room, 1)
        return True
    except matrix.MatrixError as error:
        if error.status == 403:
            return False
        raise


def listed(app: App, name: str) -> List[Dict[str, Any]]:
    """The room list's cells whose label holds `name`."""
    return [n for n in app.tree() if n["role"] == "AXCell"
            and name in " ".join(n.get(k) or "" for k in ("title", "description", "value"))]


def create_public_room(owner: matrix.User, name: str) -> str:
    return owner.call("POST", "/_matrix/client/v3/createRoom", {"name": name, "preset": "public_chat"})["room_id"]


def state(viewer: matrix.User, room: str, kind: str) -> Optional[Dict[str, Any]]:
    """The full state event `kind` (empty state key) of `room`, as `viewer` reads the room's state."""
    return next((e for e in viewer.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state")
                 if e.get("type") == kind and e.get("state_key") == ""), None)


def controls(app: App, words: List[str]) -> List[str]:
    """Labels of the window's buttons, links and menu items holding any of `words` (ignoring case)."""
    found = []
    for node in app.tree():
        if node["role"] not in ("AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCell"):
            continue
        text = " ".join(node.get(k) or "" for k in ("title", "description", "value"))
        if any(word.lower() in text.lower() for word in words):
            found.append(f"{node['role']} “{text.strip()}”")
    return found


def forget_question(app: App) -> bool:
    """Chooses Conversation › Forget Conversation… (refused while the item is disabled) and says whether its question's
    Forget button showed."""
    if app.find(role="AXButton", exact="Forget"):
        return True
    app.ax("menu", "Conversation/Forget Conversation…", check=False)
    return app.find(role="AXButton", exact="Forget") is not None


@row("B13", "Leave and forget; follow a room upgrade", unlocked=True)
def b13(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)

    # Leaving: Conversation › Leave Conversation… and its question's Leave.
    keep_name, leave_name = f"Stays {tag}", f"Leave me {tag}"
    keep_room = bob.create_room(keep_name, invite=[alice.user_id])
    alice.join(keep_room)
    leave_room = steps.open_room(t, app, alice, bob, leave_name)
    app.menu("Conversation/Leave Conversation…")
    app.wait_for("the leave question's Leave button", 15, role="AXButton", exact="Leave")
    app.press("role=AXButton;exact=Leave")
    event = t.wait(f"the server to show alice's leave of “{leave_name}”",
                   lambda: (lambda e: e if e and e["content"].get("membership") == "leave" else None)(
                       member_event(bob, leave_room, alice.user_id)), 30)
    t.check(event["sender"] == alice.user_id,
            f"the server holds alice's leave of “{leave_name}” sent by {event['sender']} (event {event['event_id']})")
    t.wait(f"“{leave_name}” to go from the room list", lambda: not listed(app, leave_name), 20)
    t.check(bool(listed(app, keep_name)), f"after the leave the room list no longer shows “{leave_name}” and still "
                                         f"shows “{keep_name}”")
    app.quit()
    app = t.launch(agent=False)
    steps.wait_shows(t, app, keep_name, timeout=40)
    t.check(not listed(app, leave_name),
            f"after a relaunch the room list shows “{keep_name}” and not the left “{leave_name}”")

    # Forgetting: a room bob removed alice from stays listed (held) until she forgets it.
    forget_name = f"Forget me {tag}"
    forget_room = steps.open_room(t, app, alice, bob, forget_name)
    bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(forget_room)}/kick",
             {"user_id": alice.user_id, "reason": "acceptance B13"})
    t.wait(f"the server to list “{forget_name}” among alice's left rooms", lambda: forget_room in left_rooms(alice), 15)
    t.check(history_readable(alice, forget_room),
            f"before the forget the server returns “{forget_name}” to alice as a left room and its history to her")
    t.check(bool(listed(app, forget_name)), f"after bob removed alice the room list still shows “{forget_name}”")
    app.select(f"role=AXCell;label={forget_name}")
    t.wait("Conversation › Forget Conversation… to open its question (the item is enabled once the app holds the "
           "removal)", lambda: forget_question(app), 30, interval=2)
    app.press("role=AXButton;exact=Forget")
    t.wait(f"the server to stop returning “{forget_name}” to alice", lambda: forget_room not in left_rooms(alice), 30)
    t.check(not history_readable(alice, forget_room),
            f"after Forget the server no longer returns “{forget_name}” among alice's left rooms and refuses its "
            f"history to her (403)")
    t.wait(f"“{forget_name}” to go from the room list", lambda: not listed(app, forget_name), 20)
    t.note(f"the room list no longer shows the forgotten “{forget_name}”")

    # Upgrading from the app: alice's own room, where she has the power; the row asks for it only if it is offered.
    own_name = f"Mine {tag}"
    own_room = create_public_room(alice, own_name)
    steps.wait_shows(t, app, own_name, timeout=20)
    app.select(f"role=AXCell;label={own_name}")
    app.wait_for(f"the composer of “{own_name}”", 15, role="AXTextArea", label="Message")
    app.menu("View/Show Details")
    app.wait_for("the details' Settings tab", 15, label="Settings")
    settings = app.find(role="AXRadioButton", label="Settings") or app.find(role="AXButton", label="Settings") \
        or app.find(role="AXTab", label="Settings")
    if settings:
        app.press(f"role={settings['role']};label=Settings")
    offered = t.wait("the details to settle", lambda: app.tree() or None, 10) and controls(app, ["Upgrade"])
    t.note(f"upgrade from the app in “{own_name}”, whose creator alice is: "
           + (f"offered as {', '.join(offered)}" if offered else "the menus and the details' Settings tab offer no "
              "control that upgrades the room, so the row checks only an upgrade made over the API"))
    del own_room

    # Following an upgrade bob makes over the API.
    old_name = f"Upgrade me {tag}"
    old_room = create_public_room(bob, old_name)
    alice.join(old_room)
    steps.wait_shows(t, app, old_name, timeout=20)
    app.select(f"role=AXCell;label={old_name}")
    app.wait_for(f"the composer of “{old_name}”", 15, role="AXTextArea", label="Message")
    version = bob.call("GET", "/_matrix/client/v3/capabilities")["capabilities"]["m.room_versions"]["default"]
    new_room = bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(old_room)}/upgrade",
                        {"new_version": version})["replacement_room"]
    tombstone = state(bob, old_room, "m.room.tombstone")
    t.check(bool(tombstone) and tombstone["content"].get("replacement_room") == new_room
            and tombstone["sender"] == bob.user_id,
            f"bob upgraded “{old_name}” to version {version}: the old room's tombstone (sender {bob.user_id}) names "
            f"{new_room}")
    create = state(bob, new_room, "m.room.create")
    t.check(bool(create) and (create["content"].get("predecessor") or {}).get("room_id") == old_room,
            f"the new room's creation event names the old room {old_room} as its predecessor (version "
            f"{create['content'].get('room_version')})")
    t.check(alice.user_id not in bob.joined_members(new_room), "alice is not yet a member of the new room")
    took = steps.wait_shows(t, app, "replaced this room with a new one", timeout=30)
    t.note(f"the open old room shows “… replaced this room with a new one” {took:.1f} s after the upgrade")

    # The old room no longer takes a message from the app (the upgrade raised its sending level above alice's).
    late = f"after the upgrade {secrets.token_hex(3)}"
    composer = app.find(role="AXTextArea", label="Message")
    if composer:
        app.set("role=AXTextArea;label=Message", late)
        app.press("role=AXButton;exact=Send")
        shown = t.wait("the app to mark the message as not sent", lambda: steps.shows(app, "Not sent"), 30)
        t.note(f"the old room still has a composer; a message sent there is marked “Not sent” ({bool(shown)})")
    else:
        t.note("the old room shows no composer after the upgrade")
    t.check(not [m for m in bob.texts(old_room) if m["body"] == late],
            f"the server holds no “{late}” in the old room")
    leaked = t.log(f'eventMessage CONTAINS "{late}"')
    t.check(not leaked, f"the unified log holds no line with the message text ({len(leaked)} found)")

    # The app offers the new room, and joining it through the app works.
    offers = controls(app, ["new room", "New Conversation", "upgraded", "Go to"])
    t.check(bool(offers), f"the old room offers the new one: {', '.join(offers) or 'no button, link or menu item'}")
    query = next(n for n in app.tree() if f"{n['role']} “" in offers[0])
    app.press(f"role={query['role']};exact={query.get('title') or query.get('description')}")
    started = time.monotonic()
    t.wait("the server to show alice joined to the new room", lambda: alice.user_id in bob.joined_members(new_room), 30)
    t.note(f"pressing {offers[0]} joined alice to the new room {time.monotonic() - started:.1f} s later")
    t.wait("the window to show the new room's composer", lambda: app.find(role="AXTextArea", label="Message"), 20)
    t.wait(f"the room list to show “{old_name}” once, as the new room",
           lambda: len(listed(app, old_name)) == 1, 20)
    t.note(f"the room list shows “{old_name}” once after the join")
