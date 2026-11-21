"""K19. Reassign and restore an application's shortcut in its own window."""

from __future__ import annotations

import backends
import kit
import rows_c10_c12 as composer
import rows_d7 as settings
import steps
from kit import Row, row

RECORDER_ID = "fabric.shortcut.window.settings"
RECORDER = f"id={RECORDER_ID}"
DEFAULT = "⌘,"
CUSTOM = "⌥⌘Y"


def open_preferences(t: Row, app: kit.App, chord: str) -> None:
    """Open Settings through its live menu equivalent and select the shortcuts pane."""
    route = composer.keys(app, chord)
    t.check("Fabric › Settings" in route, f"{chord} reaches Settings through the menu")
    steps.select_settings_row(t, app, "Keyboard Shortcuts")


def assignment(t: Row, app: kit.App, keys: str) -> None:
    """Read the named command's current key from its native record control."""
    def showing() -> bool:
        found = app.find(role="AXButton", label=RECORDER_ID)
        if found is None:
            return False
        return any(keys in text for text in kit.tree_texts([found]))

    try:
        t.wait(f"Settings to show {keys} for the Settings command", showing, 20)
    except kit.Fail:
        window = settings.settings_window(app)
        if window:
            contents = [node for node in app.tree() if node["path"].startswith(window["path"] + "/")]
            t.note(f"Settings accessibility snapshot begins {kit.tree_texts(contents)[:36]}")
            t.note(f"Shortcut button identifiers begin {[n.get('identifier') for n in contents if n['role'] == 'AXButton'][:18]}")
        raise
    t.note(f"Settings shows {keys} for the Settings command")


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
    assignment(t, app, DEFAULT)
    app.press(RECORDER)
    app.ax("keys", RECORDER, "opt+cmd+y", backend=backends.IN_APP)
    assignment(t, app, CUSTOM)
    settings.close_settings(t, app)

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

    open_preferences(t, app, "cmd+,")
    assignment(t, app, DEFAULT)
