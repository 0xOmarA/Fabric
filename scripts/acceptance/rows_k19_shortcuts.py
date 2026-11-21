"""K19. Reassign and restore an application's shortcut in its own window."""

from __future__ import annotations

import backends
import kit
import rows_c10_c12 as composer
import rows_d7 as settings
import steps
from kit import Row, row

HELP = "Fabric Help"
DEFAULT = "Fabric Help ⌘/, ⌘Ö, ⌘・, ⌘', ⌘À"
SEARCH = "role=AXTextField;exact=Search commands or keys"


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
    """Open the Keyboard Shortcuts pane and search for the command to rebind."""
    composer.keys(app, "cmd+,")
    steps.select_settings_row(t, app, "Keyboard Shortcuts")
    app.wait_for("the command search field", 20, role="AXTextField", exact="Search commands or keys")
    press_keys(app, SEARCH, "cmd+a", "text:Fabric Help")


@row("K19", "A custom shortcut takes effect in the menu and the running window, and Restore Defaults brings back the original key")
def k19(t: Row) -> None:
    """Use the live recorder, menu equivalent and shortcut panel without posting keys."""
    app, _, _, _ = composer.open_room(t)
    open_preferences(t, app)
    recorder = f"role=AXButton;exact={DEFAULT}"
    app.wait_for("the default shortcut recorder", 20, role="AXButton", exact=DEFAULT)
    app.press(recorder)
    press_keys(app, recorder, "opt+cmd+y")
    app.wait_for("the new binding in settings", 20, role="AXButton", exact="Fabric Help ⌥⌘Y")
    settings.close_settings(t, app)

    new_key = composer.keys(app, "opt+cmd+y")
    t.check("Help › Fabric Help" in new_key, "the menu assigns the new combination to Fabric Help")
    close_help(t, app)

    open_preferences(t, app)
    app.press("role=AXButton;exact=Restore Defaults…")
    app.wait_for("the Restore Defaults confirmation", 20, role="AXButton", exact="Restore Defaults")
    app.press("role=AXButton;exact=Restore Defaults")
    app.wait_for("the original assignment in settings", 20, role="AXButton", exact=DEFAULT)
    settings.close_settings(t, app)

    default = composer.keys(app, "cmd+/")
    t.check("Help › Fabric Help" in default, "the menu restores Command-slash to Fabric Help")
    close_help(t, app)
