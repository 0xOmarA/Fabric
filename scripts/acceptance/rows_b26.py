"""B26. Which activity shows among messages is chosen per kind in Settings and per conversation, and the choice follows
the account to its other device (DESIGN 3.8.8.4 to 3.8.8.6).

The row signs alice in through the window, with bob in one conversation with her, and checks from outside the app:

- Settings › Messages & media: the section "Activity in conversations" shows its seven checkboxes checked; unchecking
  "Show when people join or leave" makes the server hold `app.fabric.activity_lines` with `joins_and_leaves: hide`
  for alice, and checking it again `show`.
- The conversation's Details › Activity row reads "Same as Settings"; its sheet's "People joining and leaving" pop-up
  offers the three states, "Same as Settings (Shown)", "Always Show" and "Always Hide" (picked with the in-app menu
  step); Always Hide with Save Changes makes the server hold the room's document with `always_hide`, and the row then
  reads "Set for this conversation"; Reset to Settings with Save Changes empties the room's kinds again.
- Alice's other device (the server's API with her own token, as her second Mac) sets `pins: always_hide` in the room's
  document: the open details' Activity row reads "Set for this conversation" without the window asking anything.

The lines appearing and disappearing in the transcript are row B27, once the message list follows the choices.
Every part runs even when an earlier one failed; the row fails when any part failed.
"""

from __future__ import annotations

import secrets
from typing import Any, Dict, Optional

import kit
import matrix
import steps
from kit import App, Fail, Row, row

TYPE = "app.fabric.activity_lines"
JOINS_BOX = "Show when people join or leave"
JOINS_POPUP = "People joining and leaving"
STATES = ("Same as Settings (Shown)", "Always Show", "Always Hide")


def global_kinds(user: matrix.User) -> Optional[Dict[str, Any]]:
    """The `kinds` of the user's global document at the server; None while it holds none."""
    try:
        return user.call("GET", f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/account_data/{TYPE}").get("kinds", {})
    except Exception:
        return None


def room_kinds(user: matrix.User, room: str) -> Optional[Dict[str, Any]]:
    """The `kinds` of the room's document at the server; None while it holds none."""
    try:
        path = f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/rooms/{matrix.quote(room)}/account_data/{TYPE}"
        return user.call("GET", path).get("kinds", {})
    except Exception:
        return None


def put_room_kinds(user: matrix.User, room: str, kinds: Dict[str, str]) -> None:
    """Writes the room's document as another device of the user does: the latest copy plus `kinds`."""
    merged = dict(room_kinds(user, room) or {})
    merged.update(kinds)
    path = f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/rooms/{matrix.quote(room)}/account_data/{TYPE}"
    user.call("PUT", path, {"v": 1, "kinds": merged})


def checked(app: App, label: str) -> Optional[bool]:
    """Whether the checkbox `label` reads checked; None while it is not drawn."""
    box = app.find(role="AXCheckBox", label=label)
    if not box:
        return None
    return str(box.get("value")) in ("1", "True", "true")


def activity_row(app: App) -> Optional[Dict[str, Any]]:
    """The details' Activity row: the element whose words are "Activity", or "Activity, <its value>" ("Activity, Same as
    Settings"). Only the fields a node has are read: the row's title is empty and its words are its description, which
    the empty title's space before them used to hide (the lander's probe of 2026-11-28, 1128-014453-7280); a room
    whose name begins with "Activity" ("Activity room …, You joined") is not the row."""
    for node in app.tree():
        words = " ".join(str(node.get(k)) for k in ("title", "description", "label") if node.get(k))
        if node["role"] in ("AXButton", "AXGroup", "AXCell") and (words == "Activity" or words.startswith("Activity, ")):
            return node
    return None


def activity_value(app: App) -> str:
    """What the Activity row reads, all its words."""
    node = activity_row(app)
    return "" if node is None else " ".join(str(node.get(k)) for k in ("title", "description", "value") if node.get(k))


def part(t: Row, name: str, failures: list, body) -> None:
    """Runs one part, keeping its failure and going on."""
    try:
        body()
    except Fail as failure:
        failures.append(f"{name}: {failure}")
        t.note(f"part failed, {name}: {failure}")


@row("B26", "Activity choices in Settings and per conversation, following the account")
def b26(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    name = f"Activity room {secrets.token_hex(2)}"
    room = steps.open_room(t, app, alice, bob, name)
    failures: list = []

    def settings() -> None:
        app.menu(f"{kit.plist_value(t.bundle, 'CFBundleName')}/Settings…")
        steps.select_settings_row(t, app, "Messages & media")
        t.wait("the section's seven checkboxes", lambda: checked(app, JOINS_BOX) is not None, 30)
        t.check(checked(app, JOINS_BOX) is True, f"“{JOINS_BOX}” reads checked before any choice")
        app.press(f"path={app.find(role='AXCheckBox', label=JOINS_BOX)['path']}")
        t.wait("the server to hold joins_and_leaves: hide", lambda: (global_kinds(alice) or {}).get("joins_and_leaves") == "hide", 30)
        t.check(checked(app, JOINS_BOX) is False, f"“{JOINS_BOX}” reads unchecked after the press")
        app.press(f"path={app.find(role='AXCheckBox', label=JOINS_BOX)['path']}")
        t.wait("the server to hold joins_and_leaves: show", lambda: (global_kinds(alice) or {}).get("joins_and_leaves") == "show", 30)
        t.note(f"Settings: the server held {global_kinds(alice)} after the box was checked again")

    def sheet() -> None:
        app.menu("View/Show Details")
        row_node = t.wait("the details' Activity row", lambda: activity_row(app), 20)
        t.check("Same as Settings" in activity_value(app), f"the Activity row reads Same as Settings: {activity_value(app)!r}")
        app.press(f"path={row_node['path']}")
        popup = t.wait(f"the sheet's pop-up “{JOINS_POPUP}”", lambda: app.find(role="AXPopUpButton", label=JOINS_POPUP), 20)
        items = [str(i.get("title") or i.get("description") or "") for i in app.in_app_menu_items(f"path={popup['path']}", JOINS_POPUP)]
        t.check(all(any(state in item for item in items) for state in STATES), f"the pop-up offers the three states: {items}")
        app.in_app_menu(f"path={popup['path']}", "Always Hide", JOINS_POPUP)
        app.press("role=AXButton;exact=Save Changes")
        t.wait("the room's document to hold joins_and_leaves: always_hide",
               lambda: (room_kinds(alice, room) or {}).get("joins_and_leaves") == "always_hide", 30)
        t.wait("the Activity row to read Set for this conversation", lambda: "Set for this conversation" in activity_value(app), 20)
        app.press(f"path={activity_row(app)['path']}")
        app.wait_for("the sheet's Reset to Settings", 20, role="AXButton", exact="Reset to Settings")
        app.press("role=AXButton;exact=Reset to Settings")
        app.press("role=AXButton;exact=Save Changes")
        t.wait("the room's document to hold no kind", lambda: room_kinds(alice, room) == {}, 30)
        t.wait("the Activity row to read Same as Settings again", lambda: "Same as Settings" in activity_value(app), 20)

    def other_device() -> None:
        put_room_kinds(alice, room, {"pins": "always_hide"})
        t.wait("another device's choice to reach the Activity row", lambda: "Set for this conversation" in activity_value(app), 30)
        t.note(f"another device wrote {room_kinds(alice, room)}; the row reads {activity_value(app)!r}")

    part(t, "Settings", failures, settings)
    part(t, "the Activity sheet", failures, sheet)
    part(t, "another device", failures, other_device)
    if failures:
        raise Fail("; ".join(failures))
