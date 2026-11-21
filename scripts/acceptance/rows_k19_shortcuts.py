"""K19. Reassign and restore an application's shortcut in its own window."""

from __future__ import annotations

import backends
import kit
import rows_c10_c12 as composer
import rows_d7 as settings
import steps
from kit import Row, row

HELP = "Fabric Help"
RECORDER_ID = "fabric.shortcut.window.fabricHelp"
RECORDER = f"id={RECORDER_ID}"
DEFAULT = "⌘/"
CUSTOM = "⌥⌘Y"


def press_keys(app: kit.App, target: str, *keys: str) -> str:
    """Deliver the combination in the test copy and read which target answered it."""
    result = app.ax("keys", target, *keys, backend=backends.IN_APP)
    return result.stdout


def help_window(app: kit.App) -> dict | None:
    """The window shown by Help, read in the test copy."""
    return app.find(role="AXWindow", exact=HELP)


def close_help(t: Row, app: kit.App) -> None:
    """Close the test copy's shortcut panel through its own native close button."""
    window = t.wait("the shortcut panel", lambda: help_window(app), 20)
    close = t.wait("the shortcut panel close button", lambda: next((
        node for node in app.tree() if node["path"].startswith(window["path"] + "/")
        and node.get("subrole") == "AXCloseButton"), None), 20)
    app.press(f"path={close['path']}")
    t.wait("the shortcut panel closes", lambda: help_window(app) is None, 20)


def open_preferences(t: Row, app: kit.App) -> None:
    """Open the Keyboard Shortcuts pane of the app's test copy."""
    composer.keys(app, "cmd+,")
    steps.select_settings_row(t, app, "Keyboard Shortcuts")


def assignment(t: Row, app: kit.App, keys: str) -> None:
    """Read the named command's current key from its native record control."""
    def showing() -> bool:
        found = next((
            node for node in app.tree() if node.get("id") == RECORDER_ID or node.get("identifier") == RECORDER_ID
        ), None)
        if found is None:
            return False
        words = kit.tree_texts([found]) + [found.get("label", "")]
        return any(keys in str(text) for text in words)

    t.wait(f"Settings to show {keys} for Fabric Help", showing, 20)
    t.note(f"Settings shows {keys} for Fabric Help")


def select_room(t: Row, app: kit.App, name: str) -> None:
    """Select the fixture conversation even if the relaunched window restores another view."""
    app.wait_for("the shortcut fixture room", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)


@row("K19", "A custom shortcut takes effect in the menu and the running window, and Restore Defaults brings back the original key")
def k19(t: Row) -> None:
    """Use the live recorder, menu equivalent and shortcut panel without posting keys."""
    server = t.server()
    reader = server.register("shortcut_reader")
    name = "Shortcut fixture"
    reader.create_room(name)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, reader)
    select_room(t, app, name)
    open_preferences(t, app)
    assignment(t, app, DEFAULT)
    app.press(RECORDER)
    press_keys(app, RECORDER, "opt+cmd+y")
    assignment(t, app, CUSTOM)
    settings.close_settings(t, app)

    new_key = composer.keys(app, "opt+cmd+y")
    t.check("Help › Fabric Help" in new_key, "the menu assigns the new combination to Fabric Help")
    close_help(t, app)

    app.quit()
    app = t.launch(agent=False)
    select_room(t, app, name)
    open_preferences(t, app)
    assignment(t, app, CUSTOM)
    app.press("role=AXButton;exact=Restore Defaults…")
    app.wait_for("the Restore Defaults confirmation", 20, role="AXButton", exact="Restore Defaults")
    app.press("role=AXButton;exact=Restore Defaults")
    assignment(t, app, DEFAULT)
    settings.close_settings(t, app)

    default = composer.keys(app, "cmd+/")
    t.check("Help › Fabric Help" in default, "the menu restores Command-slash to Fabric Help")
    close_help(t, app)
