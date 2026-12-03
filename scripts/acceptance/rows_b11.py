"""B11. Room settings: name, topic, picture, join rule, history visibility, guest access, power levels, addresses.

The row signs alice in through the window and works in three rooms:

- "Settings room": alice created it over the API, so she holds power 100; bob is promoted to 100 as well, and carol
  joins at the default level. Each setting is changed from the window's Details > Settings tab and read back from the
  server as its state event; then bob changes each one over the API and the tab must show his value. Then, from the
  same tab: a picture chosen through Name and photo's Edit (its VoiceOver action Choose Photo…, answered by the test
  copy's chooser folder, so no open panel shows) and saved becomes the server's `m.room.avatar`; a permission's Edit
  changes its level in `m.room.power_levels`; Make Someone a Moderator or Admin… makes carol a moderator and her row's
  Change makes her a member again; the published address is set (the server's directory resolves it and
  `m.room.canonical_alias` names it), an alternative is added and removed (`alt_aliases`); dave, banned over the API,
  is listed under Banned People, and the row's accessible Unban button lifts the ban on the server. Each time
  the card shows what the server then holds. The pop-up of a level choice is picked with the in-app menu step.
- "Bob's room": bob created it and alice joined at power 0. The Details sheet must not offer the Settings tab, nor any
  Edit or Allow guests control.
- The same room after bob lets power 0 change the topic only: the Settings tab may show, with Edit on Topic and no
  control for anything else.

Every part runs even when an earlier one failed, so one run lists every defect; the row fails when any part failed.
"""

from __future__ import annotations

import hashlib
import json
import os
import secrets
import struct
import time
import urllib.request
import zlib
from pathlib import Path
from typing import Callable, Dict, List, Optional

import matrix
import backends
import steps
from kit import App, Fail, Row, row

SETTINGS_CARDS = ("Name", "Topic", "Who can join", "New members can read")
JOIN_RULE_WORDS = {"invite": "Only invited people", "public": "Anyone", "knock": "People who ask to join"}
HISTORY_WORDS = {"invited": "Invited people, from when they were invited", "joined": "Members, from when they joined",
                 "shared": "Joined members, all history", "world_readable": "Anyone, all history without joining"}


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


def download(user: matrix.User, mxc: str) -> bytes:
    """The bytes the server serves for `mxc`, fetched as `user` (authenticated media)."""
    server_name, media = mxc[len("mxc://"):].split("/", 1)
    request = urllib.request.Request(f"{user.base}/_matrix/client/v1/media/download/{server_name}/{media}")
    request.add_header("Authorization", "Bearer " + user.token)
    with urllib.request.urlopen(request, timeout=30) as response:
        return response.read()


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


def choose_in_prompt(t: Row, app: App, option: str, what: str) -> None:
    """Chooses `option` in the open prompt: from its pop-up, or by pressing the option itself; when neither shows, the
    failure names the prompt's elements."""
    def sheet_nodes() -> List[dict]:
        tree = app.tree()
        sheets = [n["path"] for n in tree if n["role"] == "AXSheet"]
        inner = max(sheets, key=lambda p: p.count("/")) if sheets else None
        return [n for n in tree if inner and n["path"].startswith(inner + "/")]

    def found() -> Optional[dict]:
        nodes = sheet_nodes()
        popup = next((n for n in nodes if n["role"] == "AXPopUpButton"), None)
        if popup is not None:
            return popup
        return next((n for n in nodes if option == (n.get("title") or n.get("description") or "").split(",")[0]
                     and "AXPress" in (n.get("actions") or [])), None)
    try:
        node = t.wait(f"{what} in the prompt", found, 15)
    except Fail:
        tree = app.tree()
        windows = [(n["path"], n.get("subrole"), n.get("title")) for n in tree if "/" not in n["path"]]
        sheets = [(n["path"], n.get("title") or n.get("description")) for n in tree if n["role"] == "AXSheet"]
        raise Fail(f"{what}: no prompt offers a pop-up or “{option}” to press; windows {windows}, sheets {sheets}") from None
    if node["role"] == "AXPopUpButton":
        app.in_app_menu(f"path={node['path']}", option, f"the prompt's {what}")
    else:
        app.press_found(f"“{option}” in the prompt", found)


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
    t.wait("the conversation header", lambda: app.find(role="AXGroup", exact="Conversation header"), 15)
    chip = t.wait(f"the header's title “{name}”", lambda: steps.header_title(app.tree(), name), 15)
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


def group_with(app: App, *words: str) -> Optional[dict]:
    """The first group whose description holds every one of `words` (a card's label row reads "<label>, <value>[, <line>]")."""
    return next((n for n in app.tree() if n["role"] == "AXGroup"
                 and all(w in n.get("description", "") for w in words)), None)


def capture_settings_row(t: Row, app: App, find_row: Callable[[], Optional[dict]], name: str, *, wrapping: bool = False) -> None:
    """Capture the real card in its scrolled sheet, at the current and minimum window widths."""
    if not os.getenv("FABRIC_ACTIVITY_E2E_DIR") or t.driver != backends.OUTSIDE:
        return
    from rows_activity_inbox import capture

    def settle_at_size(width: int, height: int):
        last_layout = None
        stable_since = 0.0

        def settled():
            nonlocal last_layout, stable_since
            bounds = app.find(role="AXWindow")["frame"]
            if tuple(bounds[2:]) != (width, height):
                return False
            layout = visible_layout()
            if not layout or layout != last_layout:
                last_layout = layout
                stable_since = time.monotonic()
                return False
            return time.monotonic() - stable_since >= 0.4

        t.wait(f"{name} settles inside its viewport at {width} by {height}", settled, 15, interval=0.2)
        return last_layout

    def capture_at_size(width: int, height: int, filename: str):
        last_layout = settle_at_size(width, height)
        capture(app, filename)
        path = Path(os.environ["FABRIC_ACTIVITY_E2E_DIR"]) / (filename + ".png")
        with path.open("rb") as bitmap:
            bitmap.seek(16)
            pixels_wide, pixels_high = struct.unpack(">II", bitmap.read(8))
        t.check(pixels_wide * height == pixels_high * width and visible_layout() == last_layout,
                f"{filename} records the visible row in the settled {width} by {height} window")
        return last_layout[1][3]

    def visible_layout():
        target = find_row()
        if not target:
            return False
        area = next((n for n in reversed(app.tree(32)) if n["role"] == "AXScrollArea"
                     and target["path"].startswith(n["path"] + "/")), None)
        if not area:
            return False
        _, top, _, height = area["frame"]
        _, y, _, h = target["frame"]
        if top <= y and y + h <= top + height:
            return tuple(area["frame"]), tuple(target["frame"])
        app.scroll(f"path={area['path']}", by=round(y + h / 2 - top - height / 2))
        return False

    window = app.find(role="AXWindow")
    width, height = window["frame"][2:]
    wide_row_height = capture_at_size(width, height, name)
    try:
        app.resize(472, 600)
        narrow_row_height = capture_at_size(472, 600, name + "-minimum")
        if wrapping:
            app.resize(472, 480)
            capture_at_size(472, 480, name + "-short-window")
            t.check(narrow_row_height > wide_row_height, "the long moderation reason gains a line at 472 pt")
            narrow, wide = 472, width
            while wide - narrow > 1:
                candidate = (narrow + wide) // 2
                app.resize(candidate, 600)
                if settle_at_size(candidate, 600)[1][3] > wide_row_height:
                    narrow = candidate
                else:
                    wide = candidate
            app.resize(narrow, 600)
            before = capture_at_size(narrow, 600, name + "-wrap-before")
            app.resize(wide, 600)
            after = capture_at_size(wide, 600, name + "-wrap-after")
            t.check(before > after, f"one point of width ({narrow} to {wide}) changes the fitted height from {before} to {after}")
    finally:
        app.resize(width, height)


def button_in(app: App, group: dict, words: str) -> Optional[dict]:
    """The button named `words` inside `group`."""
    return next((n for n in app.tree() if n["path"].startswith(group["path"] + "/") and n["role"] == "AXButton"
                 and words in (n.get("title"), n.get("description"))), None)


def prompt_button(app: App, words: str, besides: Optional[dict] = None) -> Optional[dict]:
    """The enabled button named `words` that is not inside `besides` (a card row whose link has the same name)."""
    return next((n for n in app.tree() if n["role"] == "AXButton" and words in (n.get("title"), n.get("description"))
                 and n.get("enabled") and not (besides and n["path"].startswith(besides["path"] + "/"))), None)


def answer_prompt(t: Row, app: App, confirm: str = "Save Changes", besides: Optional[dict] = None) -> None:
    """Presses the open prompt's `confirm` and waits until it closed."""
    button = t.wait(f"the prompt's {confirm}", lambda: prompt_button(app, confirm, besides), 15)
    app.press(f"path={button['path']}")
    t.wait(f"the prompt's {confirm} to go", lambda: confirm not in (
        (node_by_path(app, button["path"]) or {}).get("title"), (node_by_path(app, button["path"]) or {}).get("description")), 15)


def levels_of(user: matrix.User, room: str) -> dict:
    return state(user, room, "m.room.power_levels") or {}


def resolves(user: matrix.User, alias: str) -> Optional[str]:
    """The room the server's directory names for `alias`, or None."""
    try:
        return user.call("GET", f"/_matrix/client/v3/directory/room/{matrix.quote(alias)}").get("room_id")
    except matrix.MatrixError as error:
        if error.status == 404:
            return None
        raise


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
    carol = server.register("carol")
    dave = server.register("dave")
    # Name and photo's Choose Photo… answers this picture from the test copy's chooser folder, so no open panel shows.
    chosen = t.folder / "room-photo-source" / "room-photo.png"
    chosen.parent.mkdir(exist_ok=True)
    chosen.write_bytes(png(96))
    appearance = os.getenv("FABRIC_EXTREME_THEME")
    arguments = {"light": ["-NSRequiresAquaSystemAppearance", "YES"], "dark": ["-AppleInterfaceStyle", "Dark"]}
    app = t.launch(agent=False, extra_env=t.choose_files(chosen), arguments=arguments.get(appearance))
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
    room = alice.create_room(name, invite=[bob.user_id, carol.user_id])
    bob.join(room)
    carol.join(room)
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

    # 3. Picture, permissions, roles and addresses changed in the app's Settings tab; the server holds each change and
    # the card shows it.
    def app_picture() -> None:
        before = (state(bob, room, "m.room.avatar") or {}).get("url")
        edit = t.wait("Edit on the Name row", lambda: edit_of(app, "Name"), 15)
        app.press(f"path={edit['path']}")
        app.wait_for("the Name and photo sheet's Save Changes", 15, role="AXButton", exact="Save Changes")
        photo = t.wait("the photo's Edit with its VoiceOver action Choose Photo…", lambda: next(
            (n for n in app.tree() if n["role"] == "AXButton"
             and any(a.startswith("Name:Choose Photo") for a in n.get("actions", []))), None), 15)
        action = next(a for a in photo["actions"] if a.startswith("Name:Choose Photo"))
        t.note(f"the photo's Edit offers {photo['actions']} through Accessibility")
        app.ax("action", f"path={photo['path']}", action)
        t.wait("Save Changes of the Name and photo sheet to be enabled after Choose Photo…",
               lambda: (app.find(role="AXButton", exact="Save Changes") or {}).get("enabled"), 20)
        app.press("role=AXButton;exact=Save Changes")
        t.wait("the Name and photo sheet to close", lambda: not app.find(role="AXButton", exact="Save Changes"), 15)
        url = t.wait("m.room.avatar on the server to name a new picture",
                     lambda: (lambda u: u if u and u != before else None)(
                         (state(bob, room, "m.room.avatar") or {}).get("url")), 45)
        data = download(bob, url)
        kind = "PNG" if data.startswith(b"\x89PNG") else "JPEG" if data.startswith(b"\xff\xd8") else repr(data[:4])
        same = hashlib.sha256(data).hexdigest() == hashlib.sha256(chosen.read_bytes()).hexdigest()
        t.check(kind in ("PNG", "JPEG"),
                f"Choose Photo… took the chooser folder's file without a panel and Save Changes set m.room.avatar to "
                f"{url}, which the server serves to bob as a {kind} image ({len(data)} bytes, "
                f"{'the chosen file byte for byte' if same else 'not byte for byte the chosen file'})")

    def app_permission() -> None:
        # Edit Permissions asks which permission, then opens its level.
        label = "Invite people"
        current = levels_of(bob, room).get("invite", 0)
        target, words = (50, "Moderators and admins") if current != 50 else (100, "Admins only")
        edit = app.wait_for("Edit Permissions in the room settings", 20, role="AXButton", exact="Edit Permissions…")
        capture_settings_row(t, app, lambda: app.find(role="AXButton", exact="Edit Permissions…"), "room-settings-permissions")
        t.note(f"the Permissions card reads “{setting_value(app, label)}” for {label} (the server's invite level is "
               f"{current})")
        app.press(f"path={edit['path']}")
        choose_in_prompt(t, app, label, "the permission to change")
        answer_prompt(t, app, "Next")
        choose_in_prompt(t, app, words, f"the {label} level")
        answer_prompt(t, app)
        t.wait(f"m.room.power_levels on the server to hold invite {target}",
               lambda: levels_of(bob, room).get("invite") == target, 20)
        t.wait(f"the {label} row to read “{words}”", lambda: (setting_value(app, label) or "").startswith(words), 20)
        t.note(f"{label}: Edit, {label}, Next, “{words}”, Save Changes: the server's m.room.power_levels holds invite "
               f"{target} and the card reads “{setting_value(app, label)}”")

    def app_roles() -> None:
        grant = t.wait("Make Someone a Moderator or Admin… in the Roles card",
                       lambda: app.find(role="AXButton", exact="Make Someone a Moderator or Admin…"), 20)
        app.press(f"path={grant['path']}")
        # Since 2800802297 the question is a member picker: Carol is found by her ID and chosen from its list.
        app.wait_for("the prompt's member field", 15, role="AXTextField", label="Find a room member")
        app.set("role=AXTextField;label=Find a room member", carol.user_id)

        def carol_offered() -> Optional[dict]:
            return next((n for n in app.tree() if n["role"] == "AXButton" and carol.user_id in (n.get("description") or "")
                         and "AXPress" in (n.get("actions") or [])), None)
        t.wait(f"{carol.user_id} among the prompt's members", carol_offered, 15)
        app.press_found(f"{carol.user_id} in the prompt's members", carol_offered)
        answer_prompt(t, app, "Next")
        choose_in_prompt(t, app, "Moderator", "the role prompt's choice")
        answer_prompt(t, app)
        t.wait(f"m.room.power_levels on the server to give {carol.user_id} 50",
               lambda: levels_of(bob, room).get("users", {}).get(carol.user_id) == 50, 20)
        row = t.wait(f"the Roles card to list {carol.user_id} as Moderator",
                     lambda: group_with(app, carol.user_id, "Moderator"), 20)
        capture_settings_row(t, app, lambda: group_with(app, carol.user_id, "Moderator"), "room-settings-moderator")
        t.note(f"Make Someone a Moderator or Admin…, {carol.user_id}, Moderator: the server gives her 50 and the "
               f"Roles card reads “{row['description']}”")
        # The role row is one element; its Change is the row's named action, as VoiceOver reaches it (SettingsPersonRowView).
        def carol_change() -> Optional[tuple]:
            found = group_with(app, carol.user_id, "Moderator")
            name = next((a for a in ((found or {}).get("actions") or []) if a.startswith("Name:Change")), None)
            return (found, name) if found and name else None
        found, name = t.wait("Change on carol's row", carol_change, 15)
        result = app.ax("action", f"path={found['path']}", name, check=False)
        if result.returncode not in (0, 4):
            raise Fail(f"Change on carol's row: {result.stderr.strip()}")
        choose_in_prompt(t, app, "Member", "the role prompt's choice")
        answer_prompt(t, app)
        default = levels_of(bob, room).get("users_default", 0)
        t.wait(f"m.room.power_levels on the server to put {carol.user_id} back at the default",
               lambda: levels_of(bob, room).get("users", {}).get(carol.user_id, default) == default, 20)
        t.wait(f"the Roles card to stop listing {carol.user_id}", lambda: not group_with(app, carol.user_id), 20)
        t.note(f"Change, Member: the server holds {carol.user_id} at the default level {default} and the Roles card "
               f"no longer lists her")

    main_alias = f"#b11-{tag}:localhost"
    other_alias = f"#b11-other-{tag}:localhost"

    def app_addresses() -> None:
        label = "Published address"
        edit = t.wait(f"Edit on the {label} row", lambda: edit_of(app, label), 20)
        app.press(f"path={edit['path']}")
        app.wait_for(f"the {label} prompt's field", 15, role="AXTextField", exact=label)
        app.set(f"role=AXTextField;exact={label}", main_alias)
        answer_prompt(t, app)
        t.wait(f"the server's directory to resolve {main_alias} to the room", lambda: resolves(bob, main_alias) == room, 20)
        t.wait(f"m.room.canonical_alias on the server to name {main_alias}",
               lambda: (state(bob, room, "m.room.canonical_alias") or {}).get("alias") == main_alias, 20)
        t.wait(f"the {label} row to read {main_alias}", lambda: (setting_value(app, label) or "").startswith(main_alias), 20)
        t.note(f"{label}: Edit, {main_alias}, Save Changes: the server's directory resolves it to the room, "
               f"m.room.canonical_alias names it, and the card reads “{setting_value(app, label)}”")
        add = t.wait("Add an Alternative Address… in the Addresses card",
                     lambda: app.find(role="AXButton", exact="Add an Alternative Address…"), 15)
        app.press(f"path={add['path']}")
        app.wait_for("the alternative's field", 15, role="AXTextField", exact="Add an alternative address")
        app.set("role=AXTextField;exact=Add an alternative address", other_alias)
        answer_prompt(t, app)
        t.wait(f"m.room.canonical_alias on the server to list {other_alias} as an alternative",
               lambda: other_alias in (state(bob, room, "m.room.canonical_alias") or {}).get("alt_aliases", []), 20)
        row = t.wait(f"the Addresses card to list {other_alias}", lambda: group_with(app, "Alternative address", other_alias), 20)
        t.note(f"Add an Alternative Address…, {other_alias}: the server's alt_aliases list it, its directory resolves it "
               f"to the room ({resolves(bob, other_alias) == room}), and the card reads “{row['description']}”")
        remove = t.wait("Remove on the alternative's row", lambda: button_in(app, row, "Remove"), 15)
        app.press(f"path={remove['path']}")
        answer_prompt(t, app, "Remove", besides=row)
        t.wait(f"m.room.canonical_alias on the server to drop {other_alias}",
               lambda: other_alias not in (state(bob, room, "m.room.canonical_alias") or {}).get("alt_aliases", []), 20)
        t.wait(f"the Addresses card to stop listing {other_alias}",
               lambda: not group_with(app, "Alternative address", other_alias), 20)
        t.note(f"Remove: the server's alt_aliases no longer list {other_alias}, the card no longer shows it, and the "
               f"address itself stays on the server as the question said (the directory resolves it: "
               f"{resolves(bob, other_alias) == room})")

    def banned_row() -> Optional[dict]:
        """Banned People's row of dave that offers the VoiceOver action Unban."""
        return next((n for n in app.tree() if any(a.startswith("Name:Unban") for a in n.get("actions", []))
                     and "dave" in n.get("description", "").lower()), None)

    def app_unban() -> None:
        reason = "The moderators reviewed the repeated invitations and asked this member to use the support room before returning."
        alice.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/ban", {"user_id": dave.user_id, "reason": reason})
        t.wait(f"the server to hold {dave.user_id} banned", lambda: bob.membership(room, dave.user_id) == "ban", 15)
        row = t.wait(f"Banned People to list {dave.user_id} with its VoiceOver action Unban", banned_row, 30)
        t.check(reason in row["description"], "the banned member and the whole moderation reason share one accessible row")
        capture_settings_row(t, app, banned_row, "room-settings-banned", wrapping=True)
        button = app.wait_for("the row's accessible Unban button", 10, role="AXButton", exact="Unban", within=row["path"])
        t.note(f"the banned row reads “{row.get('description')}” and offers an Unban button")
        app.press(f"path={button['path']}")
        t.wait(f"the server to lift the ban of {dave.user_id}", lambda: bob.membership(room, dave.user_id) != "ban", 20)
        t.wait(f"Banned People to stop listing {dave.user_id}", lambda: banned_row() is None, 20)
        t.note(f"the accessible Unban button lifted the ban on the server ({dave.user_id} now "
               f"{bob.membership(room, dave.user_id)}) and Banned People no longer lists the row")

    part("picture from the app", app_picture)
    part("power levels from the app", app_permission)
    part("roles from the app", app_roles)
    part("addresses from the app", app_addresses)
    part("banned people: Unban through VoiceOver", app_unban)

    # 4. Without the power, no control.
    plain = f"Bob's room {tag}"
    other = bob.create_room(plain, invite=[alice.user_id])
    alice.join(other)

    def no_power() -> None:
        close_details(t, app)
        steps.wait_shows_anywhere(t, app, plain, timeout=30)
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


    if failures:
        raise Fail(f"{len(failures)} part(s) failed: " + " ; ".join(failures))
