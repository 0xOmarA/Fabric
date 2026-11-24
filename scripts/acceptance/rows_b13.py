"""B13. Leave and forget a room; follow a room upgrade."""

from __future__ import annotations

import json
import secrets
import time
import urllib.parse
from typing import Any, Dict, List, Optional

import kit
import matrix
import steps
from kit import App, Fail, Row, row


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


def plain(text: Optional[str]) -> str:
    """`text` without the invisible direction marks the app wraps names and numbers in."""
    return (text or "").replace("\u2068", "").replace("\u2069", "")


def cells(app: App, table: str) -> List[Dict[str, Any]]:
    """The cells of the window's table described as `table` (“Rooms” for the room list, “Messages” for the transcript),
    each with its label as `text`, direction marks removed."""
    tree = app.tree()
    tables = [n["path"] + "/" for n in tree if n["role"] == "AXTable" and n.get("description") == table]
    return [dict(n, text=plain(" ".join(n.get(k) or "" for k in ("title", "description", "value")))) for n in tree
            if n["role"] == "AXCell" and any(n["path"].startswith(t) for t in tables)]


def listed(app: App, name: str) -> List[Dict[str, Any]]:
    """The room list's cells whose label holds `name`."""
    return [n for n in cells(app, "Rooms") if name in n["text"]]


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
        if node["role"] not in ("AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton"):
            continue
        text = plain(" ".join(node.get(k) or "" for k in ("title", "description", "value")))
        if any(word.lower() in text.lower() for word in words):
            found.append(f"{node['role']} “{text.strip()}”")
    return found


def details(t: Row, app: App, name: str) -> str:
    """Opens the shown conversation's details sheet by the header's room name (a window-level menu item does nothing
    while the app is not frontmost, and the runner never brings it forward); returns the sheet's tree path."""
    def title() -> Optional[Dict[str, Any]]:
        return steps.header_title(app.tree(), name)

    try:
        t.wait(f"the header's title button “{name}”", title, 20)
    except Fail:
        header = next((n for n in app.tree() if n["role"] == "AXGroup" and n.get("description") == "Conversation header"), None)
        shown = [f"{n['role']} “{n.get('description') or n.get('title') or n.get('value') or ''}”" for n in app.tree()
                 if header and n["path"].startswith(header["path"] + "/")]
        raise Fail(f"the header of “{name}” offers no title button to open the details within 20 s; the header shows "
                   f"{shown if header else 'no group described “Conversation header”'}")
    button = title()
    if button is None:
        raise Fail(f"the header of “{name}” lost its title button before the press")
    app.press(f"path={button['path']}")
    sheet = t.wait(f"the details of “{name}”", lambda: app.find(role="AXGroup", exact="Conversation Details"), 20)
    return sheet["path"]


def inside(app: App, path: str, role: str, exact: str) -> Optional[Dict[str, Any]]:
    """The first `role` element under `path` whose title or description is `exact`."""
    return next((n for n in app.tree() if n["path"].startswith(path + "/") and n["role"] == role
                 and exact in (n.get("title"), n.get("description"))), None)


def press_inside(t: Row, app: App, path: str, role: str, exact: str, timeout: float = 20) -> None:
    node = t.wait(f"“{exact}” in the details", lambda: inside(app, path, role, exact), timeout)
    app.press(f"path={node['path']}")


def answer(t: Row, app: App, button: str, question: str) -> float:
    """Waits for the question sheet's `button` and presses it; returns the seconds the question took to show."""
    started = time.monotonic()
    node = t.wait(f"the question “{question}” with its {button} button",
                  lambda: kit.find_named(app.tree(), "AXButton", button), 30)
    took = time.monotonic() - started
    app.press(f"path={node['path']}")
    return took


def close_details(t: Row, app: App, path: str) -> None:
    if inside(app, path, "AXButton", "Close"):
        press_inside(t, app, path, "AXButton", "Close")
        t.wait("the details to close", lambda: not app.find(role="AXGroup", exact="Conversation Details"), 15)


@row("B13", "Leave and forget; follow a room upgrade", unlocked=True)
def b13(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    scan = kit.LeakScan(t)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)

    # Leaving: the details' Leave conversation and its question's Leave.
    keep_name, leave_name = f"Stays {tag}", f"Leave me {tag}"
    keep_room = bob.create_room(keep_name, invite=[alice.user_id])
    alice.join(keep_room)
    leave_room = steps.open_room(t, app, alice, bob, leave_name)
    sheet = details(t, app, leave_name)
    press_inside(t, app, sheet, "AXButton", "Leave conversation")
    took = answer(t, app, "Leave", "Leave this room?")
    t.note(f"the details' Leave conversation asked “Leave this room?” ({took:.1f} s); answered Leave")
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
    t.wait(f"the relaunched room list to show “{keep_name}”", lambda: listed(app, keep_name), 40)
    t.check(not listed(app, leave_name),
            f"after a relaunch the room list shows “{keep_name}” and not the left “{leave_name}”")

    # Forgetting: a room bob removed alice from stays listed (held) until she forgets it; a room she left herself
    # leaves the list at once and the app offers no forget for it.
    forget_name = f"Forget me {tag}"
    forget_room = steps.open_room(t, app, alice, bob, forget_name)
    bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(forget_room)}/kick",
             {"user_id": alice.user_id, "reason": "acceptance B13"})
    t.wait(f"the server to list “{forget_name}” among alice's left rooms", lambda: forget_room in left_rooms(alice), 15)
    t.check(history_readable(alice, forget_room),
            f"before the forget the server returns “{forget_name}” to alice as a left room and its history to her")
    t.wait(f"the app to show alice's removal from “{forget_name}” (its composer gone)",
           lambda: not app.find(role="AXTextArea", label="Message"), 30)
    t.check(bool(listed(app, forget_name)), f"after bob removed alice the room list still shows “{forget_name}”")
    sheet = details(t, app, forget_name)
    press_inside(t, app, sheet, "AXButton", "Forget conversation…", timeout=30)
    took = answer(t, app, "Forget", f"Forget “{forget_name}”?")
    t.note(f"the details' Forget conversation… asked its question ({took:.1f} s); answered Forget")
    t.wait(f"the server to stop returning “{forget_name}” to alice", lambda: forget_room not in left_rooms(alice), 30)
    t.check(not history_readable(alice, forget_room),
            f"after Forget the server no longer returns “{forget_name}” among alice's left rooms and refuses its "
            f"history to her (403)")
    t.wait(f"“{forget_name}” to go from the room list", lambda: not listed(app, forget_name), 20)
    t.note(f"the room list no longer shows the forgotten “{forget_name}”")

    # Upgrading from the app: alice's own room, where she has the power; the row asks for it only if it is offered.
    own_name = f"Mine {tag}"
    own_room = create_public_room(alice, own_name)
    t.wait(f"the room list to show “{own_name}”", lambda: listed(app, own_name), 20)
    app.select(f"role=AXCell;label={own_name}")
    app.wait_for(f"the composer of “{own_name}”", 15, role="AXTextArea", label="Message")
    sheet = details(t, app, own_name)
    tabs = [kit.name_of(n) for n in app.tree() if n["path"].startswith(sheet + "/") and n["role"] == "AXRadioButton"]
    if "Settings" in tabs:
        press_inside(t, app, sheet, "AXRadioButton", "Settings")
        t.wait("the Settings tab to show", lambda: (inside(app, sheet, "AXRadioButton", "Settings") or {}).get("value") == "1", 15)
    offered = controls(app, ["Upgrade"])
    t.note(f"upgrade from the app in “{own_name}”, whose creator alice is (details tabs {', '.join(tabs)}): "
           + (f"offered as {', '.join(offered)}" if offered else "no control upgrades the room, so the row checks only "
              "an upgrade made over the API"))
    close_details(t, app, sheet)
    del own_room

    # Following an upgrade bob makes over the API.
    old_name = f"Upgrade me {tag}"
    old_room = create_public_room(bob, old_name)
    alice.join(old_room)
    t.wait(f"the room list to show “{old_name}”", lambda: listed(app, old_name), 20)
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
    upgraded = time.monotonic()
    line = t.wait("the old room's transcript to show the replacement",
                  lambda: next((n["text"] for n in cells(app, "Messages") if "replaced this room with a new one" in n["text"]),
                               None), 30)
    t.note(f"the open old room's transcript shows “{line}” {time.monotonic() - upgraded:.1f} s after the upgrade")

    # The old room no longer takes a message from the app (the upgrade raised its sending level above alice's).
    late = f"after the upgrade {secrets.token_hex(3)}"
    composer = app.find(role="AXTextArea", label="Message")
    if composer:
        app.set("role=AXTextArea;label=Message", late)
        app.press("role=AXButton;exact=Send")
        marked = t.wait("the transcript to mark the message as not delivered",
                        lambda: next((n["text"] for n in cells(app, "Messages")
                                      if late in n["text"] and "not delivered" in n["text"]), None), 45)
        t.note(f"the old room still has a composer; the message sent there shows in the transcript as “{marked}”")
    else:
        t.note("the old room shows no composer after the upgrade")
    absent, why = bob.text_absent(old_room, late)
    t.check(absent, f"the server holds no “{late}” in the old room: {why}")
    leaked = scan.leaks([late])
    t.check(not leaked, f"the app's unified log holds no line with the message text ({len(leaked)} found: {leaked[:3]})")

    # The app offers the new room, and joining it through the app works.
    offers = controls(app, ["new room", "New Conversation", "upgraded", "Go to"])
    t.check(bool(offers), f"the old room offers the new one: {', '.join(offers) or 'no button, link or menu item'}")
    # The control is picked by its own label: a test on the role alone held for every button of the window, and the row
    # pressed the first one, the rail's own-account button (AXError -25204), not the offer.
    query = next(n for n in app.tree() if offers[0] == f"{n['role']} “{plain(' '.join(n.get(k) or '' for k in ('title', 'description', 'value'))).strip()}”")
    app.press(f"role={query['role']};exact={query.get('title') or query.get('description')}")
    started = time.monotonic()
    t.wait("the server to show alice joined to the new room", lambda: alice.user_id in bob.joined_members(new_room), 30)
    t.note(f"pressing {offers[0]} joined alice to the new room {time.monotonic() - started:.1f} s later")
    t.wait("the window to show the new room's composer", lambda: app.find(role="AXTextArea", label="Message"), 20)
    t.wait(f"the room list to show “{old_name}” once, as the new room",
           lambda: len(listed(app, old_name)) == 1, 20)
    t.note(f"the room list shows “{old_name}” once after the join")
