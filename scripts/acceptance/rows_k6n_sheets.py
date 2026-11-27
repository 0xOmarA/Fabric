"""K6N: every kind of sheet tells VoiceOver what opened.

AppKit gives an attached sheet no accessibility name: a reader from outside (VoiceOver, this runner) sees an `AXSheet`
with an empty title and description, whatever the sheet's title. The app names each sheet by its title (SheetWindow,
and `sheetName` for SwiftUI sheets). This row opens four sheets and a main-pane preview and reads each one's role and
name from outside, by process id, as VoiceOver does:

- the first-run page right after signing in: a sheet titled by its page when first run comes as a sheet (after Add
  Account), and otherwise, as after the first sign-in on a Mac, the page inline in the sign-in surface, named by its
  title in the window (FirstRunCoordinator; the row waited for a sheet there since first run moved inline);
- the room's Details, from the header's title (the details sheet, titled by the room);
- a room's preview, from a link to it in a message (a group, titled "Conversation Preview");
- Room Settings' Edit on the Topic row, over the Details sheet of a room alice made (a form sheet presented by a view
  controller, in the window AppKit builds for it, titled "Edit topic");
- Settings > Privacy & Security > Set Up Recovery… (a SwiftUI sheet in the Settings window, titled "Set up recovery").

Each part checks the native role and the name (title or description), and fails on an unnamed surface; the parts run on, so one failure does not hide the others.
"""

from __future__ import annotations

import secrets
from typing import Any, Callable, Dict, List, Optional

import kit
import rows_b11 as b11
import rows_b14_b15_c4 as b15
import rows_d7 as d7
import steps
from kit import App, Fail, Row, row
from matrix import quote


def sheet_node(app: App, inside: Optional[str] = None) -> Optional[Dict[str, Any]]:
    """The sheet in front: the first AXSheet, within the window at path `inside` when given."""
    for node in app.tree():
        if node["role"] == "AXSheet" and (inside is None or node["path"].startswith(inside + "/")):
            return node
    return None


def name_of(node: Dict[str, Any]) -> str:
    """What VoiceOver reads as an element's name: its title, else its description, without direction isolates."""
    return b15.plain(node.get("title") or node.get("description") or "")


def read_sheet(t: Row, app: App, what: str, expected: str, inside: Optional[str] = None) -> str:
    """Reads the sheet in front, which must be named `expected`; returns the evidence line."""
    sheet = t.wait(f"the {what} sheet", lambda: sheet_node(app, inside), 60)
    named = name_of(sheet)
    line = (f"{what}: role {sheet['role']}, title “{b15.plain(sheet.get('title'))}”, description "
            f"“{b15.plain(sheet.get('description'))}”")
    if named != expected:
        raise Fail(f"{line}: VoiceOver would announce {('“' + named + '”') if named else 'no name'}, not “{expected}”")
    return line


@row("K6N", "Every kind of sheet tells VoiceOver what opened", unlocked=True)
def k6n(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice, keep_first_run=True)
    failures: List[str] = []

    def part(name: str, body: Callable[[], str]) -> None:
        try:
            t.note(body())
        except Fail as failure:
            failures.append(f"{name}: {failure}")
            t.note(f"PART FAILED, {name}: {failure}")

    def first_run() -> str:
        page = t.wait("the first-run page after signing in", lambda: steps.first_run_page(app), 60)
        if sheet_node(app, None) is not None:
            return read_sheet(t, app, "first-run", page)
        # Inline in the sign-in surface: the page's title is a text of the window, which VoiceOver reads as it opens.
        if page not in app.texts():
            raise Fail(f"first run shows inline but its title “{page}” is not a text of the window")
        return f"first-run: inline in the sign-in surface, no sheet, the page titled “{page}” as a text of the window"

    part("first run", first_run)
    steps.skip_first_run(t, app, required=False)

    room = f"Sheets {tag}"
    steps.open_room(t, app, alice, bob, room)

    def details() -> str:
        b11.open_details(t, app, room)
        try:
            return read_sheet(t, app, "Details", room)
        finally:
            b11.close_details(t, app)

    part("details", details)

    def room_setting() -> str:
        # A room alice made, so its power levels let her change the topic: the app offers the Settings tab, and the
        # Topic row's Edit, only where the room allows them.
        admin_room = f"Settings {tag}"
        steps.open_room(t, app, bob, alice, admin_room)
        b11.open_details(t, app, admin_room)
        try:
            b11.open_settings_tab(t, app)
            before = {n["path"] for n in app.tree() if n["role"] == "AXSheet"}
            edit = t.wait("Edit on the Topic row", lambda: b11.edit_of(app, "Topic"), 15)
            app.press(f"path={edit['path']}")
            app.wait_for("the Edit topic sheet's Save Changes", 15, role="AXButton", exact="Save Changes")
            sheet = t.wait("the Edit topic sheet", lambda: next(
                (n for n in app.tree() if n["role"] == "AXSheet" and n["path"] not in before), None), 30)
            line = (f"Edit topic: role {sheet['role']}, title “{b15.plain(sheet.get('title'))}”, description "
                    f"“{b15.plain(sheet.get('description'))}”")
            named = name_of(sheet)
            if named != "Edit topic":
                raise Fail(f"{line}: VoiceOver would announce {('“' + named + '”') if named else 'no name'}, not “Edit topic”")
            return line
        finally:
            b11.leave_sheet(app)
            t.wait("the Edit topic sheet to close", lambda: not app.find(role="AXButton", exact="Save Changes"), 15)
            b11.close_details(t, app)

    part("Room Settings edit", room_setting)

    def preview() -> str:
        alpha_name = f"Preview {tag}"
        alpha = b15.public_room(bob, alpha_name, "a room anyone may read", world_readable=True)
        link = f"https://matrix.to/#/{alpha}?via=localhost"
        bob.call("PUT", f"/_matrix/client/v3/rooms/{quote(t.room)}/send/m.room.message/{secrets.token_hex(8)}",
                 {"msgtype": "m.text", "body": f"see {alpha_name}: {link}", "format": "org.matrix.custom.html",
                  "formatted_body": f'see <a href="{link}">{alpha_name}</a>'})

        def press_link() -> bool:
            # The link to a room alice has not joined reads its bare room ID (`b15.unjoined_room_link`).
            node = b15.unjoined_room_link(app, alpha)
            if node is None:
                return False
            try:
                app.press(f"path={node['path']}")
            except Fail:
                return False
            return True
        t.wait(f"a press on the link to “{alpha_name}” ({alpha})", press_link, 60)
        pane = t.wait(f"the preview of “{alpha_name}”", lambda: b15.preview_pane(app, alpha_name), 60)
        try:
            t.check(sheet_node(app) is None, "the conversation preview is in the main window")
            return f"room preview: role {pane['role']}, name “{name_of(pane)}”"
        finally:
            close = b15.under(app, pane, "AXButton", "Close")
            if close:
                app.press(f"path={close['path']}")
                t.wait("the preview to close", lambda: b15.preview_pane(app, alpha_name) is None, 30)

    part("room preview", preview)

    def recovery() -> str:
        d7.open_privacy(t, app)
        window = t.wait("the Settings window", lambda: d7.settings_window(app), 30)
        d7.press_in_settings(t, app, "Set Up Recovery…")
        try:
            return read_sheet(t, app, "Set Up Recovery", "Set up recovery", inside=window)
        finally:
            if sheet_node(app, window):
                d7.press_in_settings(t, app, "Cancel", 30)

    part("Set Up Recovery", recovery)
    if failures:
        raise Fail(f"{len(failures)} of 5 surfaces: " + " | ".join(failures))
