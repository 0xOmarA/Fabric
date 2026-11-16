"""B11. Room settings: name, topic, picture, join rule, history visibility, guest access, power levels, addresses.

The row signs alice in through the window and works in three rooms:

- "Settings room": alice created it over the API, so she holds power 100; bob is promoted to 100 as well. Each setting
  is changed from the window's Details > Settings tab and read back from the server as its state event; then bob
  changes each one over the API and the tab must show his value.
- "Bob's room": bob created it and alice joined at power 0. The Details sheet must not offer the Settings tab, nor any
  Edit or Allow guests control.
- The same room after bob lets power 0 change the topic only: the Settings tab may show, with Edit on Topic and no
  control for anything else.

Every part runs even when an earlier one failed, so one run lists every defect; the row fails when any part failed.
"""

from __future__ import annotations

import json
import secrets
import struct
import urllib.request
import zlib
from pathlib import Path
from typing import Callable, Dict, List, Optional

import matrix
import steps
from kit import App, Fail, Row, row

SETTINGS_CARDS = ("Name", "Topic", "Who can join", "New members can read")
JOIN_RULE_WORDS = {"invite": "Only invited people", "public": "Anyone", "knock": "People who ask to join"}
HISTORY_WORDS = {"invited": "Since they were invited", "joined": "Since they joined", "shared": "Everything",
                 "world_readable": "Anyone, even without joining"}


# MARK: The server's side


def state(user: matrix.User, room: str, event_type: str) -> Optional[dict]:
    try:
        return user.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/{event_type}/")
    except matrix.MatrixError as error:
        if error.status == 404:
            return None
        raise


def put_state(user: matrix.User, room: str, event_type: str, content: dict) -> str:
    return user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/{event_type}/", content)["event_id"]


def png(side: int = 64) -> bytes:
    """A small opaque PNG, a colour of its own each run."""
    colour = bytes(secrets.token_bytes(3))
    raw = b"".join(b"\x00" + colour * side for _ in range(side))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def upload(user: matrix.User, data: bytes, name: str) -> str:
    request = urllib.request.Request(f"{user.base}/_matrix/media/v3/upload?filename={matrix.quote(name)}", data=data,
                                     method="POST")
    request.add_header("Content-Type", "image/png")
    request.add_header("Authorization", "Bearer " + user.token)
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.loads(response.read().decode())["content_uri"]


# MARK: The window's side


def node_by_path(app: App, path: str) -> Optional[dict]:
    return next((n for n in app.tree() if n["path"] == path), None)


def setting_row(app: App, label: str) -> Optional[dict]:
    """The Settings tab's label row of `label`: a group whose description reads "<label>, <value>[, <line>]"."""
    for node in app.tree():
        if node["role"] == "AXGroup" and node.get("description", "").startswith(label + ", "):
            return node
    return None


def setting_value(app: App, label: str) -> Optional[str]:
    found = setting_row(app, label)
    return found["description"][len(label) + 2:] if found else None


def edit_of(app: App, label: str) -> Optional[dict]:
    """The Edit link inside the label row of `label`, or None when the row offers none."""
    found = setting_row(app, label)
    if not found:
        return None
    prefix = found["path"] + "/"
    return next((n for n in app.tree() if n["path"].startswith(prefix) and n["role"] == "AXButton"
                 and "Edit" in (n.get("title"), n.get("description"))), None)


def guests_box(app: App) -> Optional[dict]:
    return next((n for n in app.tree() if n["role"] == "AXCheckBox" and "Allow guests" in
                 (n.get("title", ""), n.get("description", ""))), None)


def controls(app: App) -> List[str]:
    """Every Edit link, Allow guests box and Turn On Encryption action the window offers, as "<role> <label> (path)"."""
    found = []
    for node in app.tree():
        words = (node.get("title") or node.get("description") or "")
        if node["role"] == "AXButton" and words in ("Edit", "Turn On Encryption…", "Turn On Encryption"):
            found.append(f"{words} ({node['path']}, enabled={node['enabled']})")
        if node["role"] == "AXCheckBox" and "Allow guests" in words:
            found.append(f"Allow guests ({node['path']}, enabled={node['enabled']})")
    return found


def open_details(t: Row, app: App, name: str) -> None:
    """Selects the room `name` in the list and opens its Details sheet (View > Show Details)."""
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 20, role="AXTextArea", label="Message")
    header = t.wait("the conversation header", lambda: app.find(role="AXGroup", exact="Conversation header"), 15)
    chip = t.wait(f"the header's title “{name}”", lambda: next(
        (n for n in app.tree() if n["path"].startswith(header["path"] + "/") and n["role"] == "AXButton"
         and name in (n.get("title"), n.get("description"))), None), 15)
    app.press(f"path={chip['path']}")
    try:
        app.wait_for("the Details sheet's About tab", 10, role="AXRadioButton", exact="About")
        t.note(f"Details of “{name}” opened from the header's title")
    except Fail:
        app.menu("View/Show Details")
        app.wait_for("the Details sheet's About tab", 20, role="AXRadioButton", exact="About")
        t.note(f"Details of “{name}” opened from View > Show Details (the header's title opened nothing)")


def close_details(t: Row, app: App) -> None:
    """Closes the Details sheet with its own Close button (View > Hide Details does nothing for an app that is not
    active, as Show Details does nothing)."""
    tree = app.tree()
    sheet = next((n["path"] for n in tree if n["role"] == "AXSheet"), None)
    if sheet is None:
        return
    close = next((n for n in tree if n["path"].startswith(sheet + "/") and n["role"] == "AXButton"
                  and "Close" in (n.get("title"), n.get("description"))), None)
    if close is None:
        raise Fail("the Details sheet has no Close button")
    app.press(f"path={close['path']}")
    t.wait("the Details sheet to close", lambda: not app.find(role="AXRadioButton", exact="About"), 20)


def open_settings_tab(t: Row, app: App) -> None:
    app.wait_for("the Settings tab", 20, role="AXRadioButton", exact="Settings")
    app.press("role=AXRadioButton;exact=Settings")
    t.wait("the Settings tab's Who can join row", lambda: setting_row(app, "Who can join"), 20)


def leave_sheet(app: App) -> None:
    """Cancels an edit sheet a failed part left open."""
    if app.find(role="AXButton", exact="Save Changes"):
        app.press("role=AXButton;exact=Cancel")


def edit_and_save(t: Row, app: App, label: str, change: Callable[[], None]) -> None:
    """Edit on `label`'s row, `change` in its sheet, then Save Changes; waits until the sheet closed."""
    edit = t.wait(f"Edit on the {label} row", lambda: edit_of(app, label), 15)
    app.press(f"path={edit['path']}")
    app.wait_for(f"the {label} sheet's Save Changes", 15, role="AXButton", exact="Save Changes")
    change()
    t.wait(f"Save Changes of the {label} sheet to be enabled",
           lambda: (app.find(role="AXButton", exact="Save Changes") or {}).get("enabled"), 10)
    app.press("role=AXButton;exact=Save Changes")
    t.wait(f"the {label} sheet to close", lambda: not app.find(role="AXButton", exact="Save Changes"), 15)


def media_files(root: Path) -> Dict[str, bytes]:
    """The account's media cache under the data root: every cached file (not the import folder) and its first bytes."""
    found = {}
    for index in root.rglob("media-index.sqlite"):
        folder = index.parent / "media"
        if folder.is_dir():
            for path in folder.iterdir():
                if path.is_file():
                    with open(path, "rb") as handle:
                        found[str(path)] = handle.read(8)
    return found


def dump(t: Row, app: App, label: str) -> None:
    """Keeps what the window exposed when a check failed, beside the row's evidence (`--keep` keeps the folder)."""
    path = t.folder / f"tree-{label}.jsonl"
    nodes = app.tree()
    path.write_text("\n".join(json.dumps(node) for node in nodes) + "\n")
    t.note(f"the window's Accessibility tree at that point ({len(nodes)} elements, app process "
           f"{'alive' if app.alive() else 'gone'}): {path}")


# MARK: The row


@row("B11", "Room settings: name, topic, picture, join rule, history visibility, guest access, power levels, addresses",
     unlocked=True)
def b11(t: Row) -> None:
    try:
        run_b11(t)
    except Fail:
        if t.apps and t.apps[-1].alive():
            dump(t, t.apps[-1], "end")
        raise


def run_b11(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    failures: List[str] = []

    def part(name: str, body: Callable[[], None]) -> None:
        try:
            body()
            t.note(f"[{name}] ok")
        except Fail as failure:
            failures.append(f"[{name}] {failure}")
            t.note(f"[{name}] FAILED: {failure}")
            dump(t, app, name.replace(" ", "-").replace(":", ""))
            try:
                leave_sheet(app)
            except Fail:
                pass

    # The admin's room.
    tag = secrets.token_hex(2)
    name = f"Settings room {tag}"
    room = alice.create_room(name, invite=[bob.user_id])
    bob.join(room)
    levels = state(alice, room, "m.room.power_levels") or {}
    levels.setdefault("users", {})[bob.user_id] = 100
    put_state(alice, room, "m.room.power_levels", levels)
    steps.wait_shows_anywhere(t, app, name, timeout=30)
    open_details(t, app, name)
    open_settings_tab(t, app)
    t.note(f"start: join rule {state(alice, room, 'm.room.join_rules')}, history "
           f"{state(alice, room, 'm.room.history_visibility')}, guests {state(alice, room, 'm.room.guest_access')}")

    # 1. Each setting changed in the window reaches the server as its state event.
    new_name = f"Renamed in Fabric {tag}"

    def app_name() -> None:
        edit_and_save(t, app, "Name", lambda: app.set("role=AXTextField;label=e.g. Design Review", new_name))
        t.wait("m.room.name on the server to hold the new name",
               lambda: (state(bob, room, "m.room.name") or {}).get("name") == new_name, 20)
        t.note(f"Name: the server's m.room.name reads “{new_name}”")

    new_topic = f"Topic set in Fabric {tag}"

    def app_topic() -> None:
        edit_and_save(t, app, "Topic", lambda: app.set("role=AXTextField;label=What it's about", new_topic))
        t.wait("m.room.topic on the server to hold the new topic",
               lambda: (state(bob, room, "m.room.topic") or {}).get("topic") == new_topic, 20)
        t.note(f"Topic: the server's m.room.topic reads “{new_topic}”")

    def app_join_rule() -> None:
        before = (state(bob, room, "m.room.join_rules") or {}).get("join_rule")
        target = "public" if before != "public" else "invite"
        edit_and_save(t, app, "Who can join",
                      lambda: app.press(f"role=AXRadioButton;label={JOIN_RULE_WORDS[target]},"))
        t.wait(f"m.room.join_rules on the server to read {target}",
               lambda: (state(bob, room, "m.room.join_rules") or {}).get("join_rule") == target, 20)
        t.note(f"Who can join: {before} -> {target} on the server")

    def app_history() -> None:
        before = (state(bob, room, "m.room.history_visibility") or {}).get("history_visibility")
        target = "joined" if before != "joined" else "invited"
        edit_and_save(t, app, "New members can read",
                      lambda: app.press(f"role=AXRadioButton;exact={HISTORY_WORDS[target]}"))
        t.wait(f"m.room.history_visibility on the server to read {target}",
               lambda: (state(bob, room, "m.room.history_visibility") or {}).get("history_visibility") == target, 20)
        t.note(f"New members can read: {before} -> {target} on the server")

    def app_guests() -> None:
        before = (state(bob, room, "m.room.guest_access") or {}).get("guest_access", "forbidden")
        box = t.wait("the Allow guests box", lambda: guests_box(app), 15)
        t.check(box["enabled"], f"Allow guests is offered to the admin (value {box.get('value')!r})")
        target = "forbidden" if before == "can_join" else "can_join"
        app.press(f"path={box['path']}")
        t.wait(f"m.room.guest_access on the server to read {target}",
               lambda: (state(bob, room, "m.room.guest_access") or {}).get("guest_access") == target, 20)
        t.note(f"Allow guests: {before} -> {target} on the server")

    part("name from the app", app_name)
    part("topic from the app", app_topic)
    part("join rule from the app", app_join_rule)
    part("history from the app", app_history)
    part("guest access from the app", app_guests)

    # 2. Each setting bob changes over the API shows in the open tab.
    def shows_value(label: str, expected: str) -> Callable[[], bool]:
        return lambda: (setting_value(app, label) or "").startswith(expected)

    def bob_name() -> None:
        value = f"Renamed by bob {tag}"
        put_state(bob, room, "m.room.name", {"name": value})
        t.wait(f"the Name row to read “{value}”", shows_value("Name", value), 30)
        t.note(f"Name row shows bob's “{value}”")

    def bob_topic() -> None:
        value = f"Topic by bob {tag}"
        put_state(bob, room, "m.room.topic", {"topic": value})
        t.wait(f"the Topic row to read “{value}”", shows_value("Topic", value), 30)
        t.note(f"Topic row shows bob's “{value}”")

    def bob_join_rule() -> None:
        current = (state(bob, room, "m.room.join_rules") or {}).get("join_rule")
        target = "knock" if current != "knock" else "invite"
        put_state(bob, room, "m.room.join_rules", {"join_rule": target})
        t.wait(f"the Who can join row to read “{JOIN_RULE_WORDS[target]}”",
               shows_value("Who can join", JOIN_RULE_WORDS[target] + ","), 30)
        t.note(f"Who can join row shows bob's {target}: “{setting_value(app, 'Who can join')}”")

    def bob_history() -> None:
        current = (state(bob, room, "m.room.history_visibility") or {}).get("history_visibility")
        target = "invited" if current != "invited" else "shared"
        put_state(bob, room, "m.room.history_visibility", {"history_visibility": target})
        t.wait(f"the New members can read row to read “{HISTORY_WORDS[target]}”",
               lambda: (setting_value(app, "New members can read") or "").split(", New members")[0]
               .startswith(HISTORY_WORDS[target]), 30)
        t.note(f"New members can read row shows bob's {target}: “{setting_value(app, 'New members can read')}”")

    def bob_guests() -> None:
        current = (state(bob, room, "m.room.guest_access") or {}).get("guest_access", "forbidden")
        target = "forbidden" if current == "can_join" else "can_join"
        put_state(bob, room, "m.room.guest_access", {"guest_access": target})
        expected = "1" if target == "can_join" else "0"
        t.wait(f"the Allow guests box to read {expected}",
               lambda: (guests_box(app) or {}).get("value") == expected, 30)
        t.note(f"Allow guests box shows bob's {target} (value {expected})")

    def bob_picture() -> None:
        before = media_files(t.root)
        image = png()
        uri = upload(bob, image, "room-picture.png")
        put_state(bob, room, "m.room.avatar", {"url": uri, "info": {"mimetype": "image/png", "w": 64, "h": 64,
                                                                   "size": len(image)}})
        fresh = t.wait("a new picture in the app's media cache after bob set m.room.avatar",
                       lambda: [p for p, head in media_files(t.root).items() if p not in before
                                and (head.startswith(b"\x89PNG") or head.startswith(b"\xff\xd8"))], 45)
        t.note(f"picture: after bob's m.room.avatar ({uri}) the app cached a new image file "
               f"({Path(fresh[0]).name[:12]}…); nothing else in the room has a picture")

    part("name from bob", bob_name)
    part("topic from bob", bob_topic)
    part("join rule from bob", bob_join_rule)
    part("history from bob", bob_history)
    part("guest access from bob", bob_guests)
    part("picture from bob", bob_picture)
    t.note("picture from the app: not driven; Name and photo > Edit > Choose Photo… opens only the system open panel "
           "(FilePanels.system), and the suite bundle offers no other way to choose a file")

    # 3. Without the power, no control.
    plain = f"Bob's room {tag}"
    other = bob.create_room(plain, invite=[alice.user_id])
    alice.join(other)

    def no_power() -> None:
        steps.wait_shows_anywhere(t, app, plain, timeout=30)
        close_details(t, app)
        open_details(t, app, plain)
        tab = app.find(role="AXRadioButton", exact="Settings")
        offered = controls(app)
        t.check(tab is None and not offered,
                f"at power 0 in “{plain}” the Details sheet offers no Settings tab and no setting control "
                f"(tab: {bool(tab)}, controls: {offered})")

    def topic_only() -> None:
        levels = state(bob, other, "m.room.power_levels") or {}
        levels.setdefault("events", {})["m.room.topic"] = 0
        put_state(bob, other, "m.room.power_levels", levels)
        close_details(t, app)
        t.wait("the server to let alice set the topic",
               lambda: (state(alice, other, "m.room.power_levels") or {}).get("events", {}).get("m.room.topic") == 0, 10)
        open_details(t, app, plain)
        open_settings_tab(t, app)
        topic_edit = edit_of(app, "Topic")
        extra = [f"{label}: Edit" for label in ("Name", "Who can join", "New members can read") if edit_of(app, label)]
        box = guests_box(app)
        if box and box["enabled"]:
            extra.append("Allow guests: enabled")
        try:
            put_state(alice, other, "m.room.name", {"name": "alice may not rename this"})
            refused = "accepted (so the check is wrong)"
        except matrix.MatrixError as error:
            refused = f"refused with {error.status}"
        t.note(f"the server, asked directly, {refused} alice's m.room.name in “{plain}”")
        t.check(topic_edit is not None and not extra,
                f"with power to change only the topic, the tab offers Edit on Topic ({topic_edit is not None}) and no "
                f"control for a setting the server would refuse (offered anyway: {extra or 'none'})")

    part("no power: no controls", no_power)
    part("topic-only power: only the topic's control", topic_only)

    # 4. Power levels and addresses: their controls are being built; until the shared app has them, the row only says
    # whether the Settings tab offers any, and checks nothing about them.
    def power_and_addresses() -> None:
        close_details(t, app)
        shown = (state(alice, room, "m.room.name") or {}).get("name", name)
        open_details(t, app, shown)
        open_settings_tab(t, app)
        tree = app.tree()
        sheet = next((n["path"] for n in tree if n["role"] == "AXSheet"), "-")
        words = [n.get("description") or n.get("title") or "" for n in tree if n["path"].startswith(sheet + "/")
                 and n["role"] in ("AXGroup", "AXButton", "AXRadioButton", "AXCheckBox")]
        found = [w for w in words if any(k in w.lower() for k in ("permission", "power", "role", "address", "alias"))]
        t.note(f"power levels and addresses: not checked; the Settings tab offers {found or 'no control for either'} "
               f"(its cards and controls: {' | '.join(w for w in words if w)[:400]})")

    part("power levels and addresses (probe only)", power_and_addresses)

    if failures:
        raise Fail(f"{len(failures)} part(s) failed: " + " ; ".join(failures))
