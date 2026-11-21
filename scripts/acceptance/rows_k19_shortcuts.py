"""K19. Reassign and restore an application's shortcut in its own window."""

from __future__ import annotations

import backends
import kit
import rows_c10_c12 as composer
import rows_d7 as settings
import steps
from kit import Row, row

COMMAND = "Settings…"
DEFAULT = "⌘,"
CUSTOM = "⌥⌘Y"


def open_preferences(t: Row, app: kit.App, chord: str) -> None:
    """Open Settings through its live menu equivalent and select the shortcuts pane."""
    route = composer.keys(app, chord)
    t.check("Fabric › Settings" in route, f"{chord} reaches Settings through the menu")
    steps.select_settings_row(t, app, "Keyboard Shortcuts")


def no_settings_key(t: Row, app: kit.App, chord: str) -> None:
    """After reassignment, the former equivalent no longer opens Settings."""
    result = app.ax("keys", composer.BOX, chord, check=False, backend=backends.IN_APP)
    t.check("Fabric › Settings" not in result.stdout and not settings.settings_window(app),
            f"{chord} no longer opens Settings")


def assignment(t: Row, app: kit.App, keys: str) -> str:
    """Read the recorder by its command name and current key as exposed to Accessibility."""
    expected = f"{COMMAND} {keys}"

    def locate() -> dict | None:
        return next((node for node in app.tree() if expected in kit.tree_texts([node])), None)

    node = t.wait(f"Settings to show {keys} for the Settings command", locate, 20)
    t.note(f"Settings shows {keys} for the Settings command ({node['role']})")
    return f"path={node['path']}"


def select_room(t: Row, app: kit.App, name: str) -> None:
    """Select the fixture conversation even if the relaunched window restores another view."""
    app.wait_for("the shortcut fixture room", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)


@row("K19", "A custom shortcut takes effect in the menu and the running window, and Restore Defaults brings back the original key")
def k19(t: Row) -> None:
    """Use the live recorder and menu equivalent without posting keys."""
    server = t.server()
    reader = server.register("shortcut_reader")
    name = "Shortcut fixture"
    reader.create_room(name)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, reader)
    select_room(t, app, name)
    open_preferences(t, app, "cmd+,")
    app.press(assignment(t, app, DEFAULT))
    window = t.wait("the Settings window for recording", lambda: settings.settings_window(app), 20)
    key = app.ax("keys", f"path={window}", "opt+cmd+y", backend=backends.IN_APP)
    t.check("taken by the window's views" in key.stdout, "the Settings recorder takes the new combination")
    assignment(t, app, CUSTOM)
    settings.close_settings(t, app)
    no_settings_key(t, app, "cmd+,")

    open_preferences(t, app, "opt+cmd+y")
    assignment(t, app, CUSTOM)

    app.quit()
    app = t.launch(agent=False)
    select_room(t, app, name)
    open_preferences(t, app, "opt+cmd+y")
    assignment(t, app, CUSTOM)
    app.press("role=AXButton;exact=Restore Defaults…")
    app.wait_for("the Restore Defaults confirmation", 20, role="AXButton", exact="Restore Defaults")
    app.press("role=AXButton;exact=Restore Defaults")
    assignment(t, app, DEFAULT)
    settings.close_settings(t, app)
    no_settings_key(t, app, "opt+cmd+y")

    open_preferences(t, app, "cmd+,")
    assignment(t, app, DEFAULT)
