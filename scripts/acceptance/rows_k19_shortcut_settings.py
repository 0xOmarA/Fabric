"""K19. Reassign and restore an application's shortcut in its own window."""

from __future__ import annotations

import json

import backends
import kit
import rows_c10_c12 as composer
import rows_d7 as settings
import steps
from kit import Row, row

COMMAND = "Settings…"
DEFAULT = "⌘,"
CUSTOM = "⌥⌘Y"
SEARCH = "role=AXTextField;label=Search commands or keys"
RECORDING = "Press the new shortcut"


def find(app: kit.App, query: str) -> dict | None:
    """Read a matching node in the hidden copy without serializing every Settings row."""
    result = app.ax("find", query, check=False, backend=backends.IN_APP)
    if result.returncode == 3:
        return None
    if result.returncode != 0:
        raise kit.ReadFailed(f"find {query}, in-app", result.returncode, result.stderr.strip())
    return json.loads(result.stdout)


def settings_path(app: kit.App) -> str:
    """Find the window that contains the Settings sidebar."""
    node = find(app, "role=AXList;exact=Settings sections")
    return node["path"].split("/")[0] if node else ""


def open_preferences(t: Row, app: kit.App, chord: str) -> None:
    """Open Settings through its live menu equivalent and select the shortcuts pane."""
    route = composer.keys(app, chord)
    t.check("Fabric › Settings" in route, f"{chord} reaches Settings through the menu")
    if steps.settings_row(app, "Keyboard Shortcuts") is not None:
        steps.select_settings_row(t, app, "Keyboard Shortcuts")
    else:
        # The rebuilt Settings list gives the in-app tree only its chosen row's words, so the row is reached as a
        # keyboard user reaches it: arrow keys in the list until the shortcuts pane's search field shows.
        listing = "role=AXList;exact=Settings sections"
        for token in ["down"] * 16 + ["up"] * 32:
            if find(app, SEARCH) is not None:
                break
            app.ax("keys", listing, token, check=False, backend=backends.IN_APP)
        t.check(find(app, SEARCH) is not None, "the arrow keys in the Settings list reach Keyboard Shortcuts")
    app.set(SEARCH, COMMAND)


def no_settings_key(t: Row, app: kit.App, chord: str) -> None:
    """After reassignment, the former equivalent no longer opens Settings."""
    result = app.ax("keys", composer.BOX, chord, check=False, backend=backends.IN_APP)
    unhandled = "no view of the window and no enabled item of the menu bar takes it"
    t.check(result.returncode == 4 and unhandled in result.stderr and not settings_path(app),
            f"{chord} is unassigned in the conversation window: {(result.stderr or result.stdout).strip()}")


def assignment(t: Row, app: kit.App, keys: str, command: str = COMMAND) -> str:
    """Read the recorder by its command name and current key as exposed to Accessibility."""
    query = f"role=AXButton;exact={command} {keys}"
    node = t.wait(f"Settings to show {keys} for {command}", lambda: find(app, query), 60)
    t.note(f"Settings shows {keys} for {command} ({node['role']})")
    return query


def record(t: Row, app: kit.App, from_keys: str, chord: str, command: str = COMMAND) -> None:
    """Give one candidate directly to the focused recorder in the test copy."""
    app.press(assignment(t, app, from_keys, command))
    recorder = assignment(t, app, RECORDING, command)
    key = app.ax("keys", recorder, chord, backend=backends.IN_APP)
    route = "taken by the window's views" if "cmd+" in chord else f"{chord}: typed"
    t.check(route in key.stdout, f"the Settings recorder takes {chord}: {key.stdout.strip()}")


def assign_editor_command(t: Row, app: kit.App, command: str, digit: str) -> None:
    """Assign a dormant editor action by finding it in the real pane."""
    app.set(SEARCH, command)
    record(t, app, "Unassigned", f"ctrl+opt+cmd+{digit}", command)
    assignment(t, app, f"⌃⌥⌘{digit}", command)


def editor_key(t: Row, app: kit.App, digit: str, current: str = DEFAULT) -> None:
    """Send a bound edit command through a visible recorder in the Settings window."""
    focused_editor_key(t, app, current, digit)


def focused_editor_key(t: Row, app: kit.App, keys: str, digit: str) -> None:
    """Deliver a row action while its Settings recorder has the keyboard."""
    row = assignment(t, app, keys)
    result = app.ax("keys", row, f"ctrl+opt+cmd+{digit}", backend=backends.IN_APP)
    t.check("taken by the window's views" in result.stdout, f"the focused setting takes its row shortcut: {result.stdout.strip()}")


def explanation(t: Row, app: kit.App, text: str, locator: str | None = None) -> None:
    """Match rendered copy while keeping bidirectional isolation out of the comparison."""
    def visible() -> bool:
        node = find(app, f"label={locator or text}")
        if not node:
            return False
        isolates = str.maketrans("", "", "\u2066\u2067\u2068\u2069")
        return any(text in value.translate(isolates) for value in kit.tree_texts([node]))

    t.wait(text, visible, 20)
    t.note(f"Settings explains: {text}")


def try_refused_and_moved_keys(t: Row, app: kit.App) -> None:
    """Check the rules, the clash's two choices, and the command's own Reset control."""
    for chord, reason in [("cmd+space", "macOS reserves this key combination."),
                          ("cmd+c", "This key combination is used for standard text editing."),
                          ("cmd+shift+return", "This key combination is kept for creating a snippet, which Fabric doesn’t support yet."),
                          ("y", "Add a modifier key for this command.")]:
        record(t, app, DEFAULT, chord)
        explanation(t, app, reason)
        app.press("role=AXButton;exact=Cancel")
        assignment(t, app, DEFAULT)

    assign_editor_command(t, app, "Record Shortcut for Focused Command", "1")
    assign_editor_command(t, app, "Clear Shortcut for Focused Command", "2")
    assign_editor_command(t, app, "Reset Shortcut for Focused Command", "3")
    assign_editor_command(t, app, "Cancel Shortcut Change", "6")
    assign_editor_command(t, app, "Move Shortcut", "7")
    app.set(SEARCH, COMMAND)
    focused_editor_key(t, app, DEFAULT, "1")
    recorder = assignment(t, app, RECORDING)
    key = app.ax("keys", recorder, "cmd+k", backend=backends.IN_APP)
    t.check("cmd+k: taken by the window's views" in key.stdout, f"the recording command takes Command-K: {key.stdout.strip()}")
    explanation(t, app, "Currently used by Jump to Conversation…. Moving it clears the other assignment.",
                "Moving it clears the other assignment.")
    editor_key(t, app, "6")
    assignment(t, app, DEFAULT)
    record(t, app, DEFAULT, "cmd+k")
    explanation(t, app, "Currently used by Jump to Conversation…. Moving it clears the other assignment.",
                "Moving it clears the other assignment.")
    editor_key(t, app, "7")
    assignment(t, app, "⌘K")
    app.set(SEARCH, "Jump to Conversation")
    assignment(t, app, "Unassigned", "Jump to Conversation…")
    app.set(SEARCH, COMMAND)

    focused_editor_key(t, app, "⌘K", "2")
    assignment(t, app, "Unassigned")
    focused_editor_key(t, app, "Unassigned", "3")
    assignment(t, app, DEFAULT)
    app.press("role=AXButton;exact=Restore Defaults…")
    explanation(t, app, "6 customized commands will return to their defaults.")
    app.press("role=AXButton;exact=Restore Defaults")
    app.set(SEARCH, "Jump to Conversation")
    assignment(t, app, "⌘K, ⌘T", "Jump to Conversation…")
    app.set(SEARCH, COMMAND)


def find_assignment_by_name_and_keys(t: Row, app: kit.App) -> None:
    """Find the changed command from its name and its current chord."""
    for text in ["Settings", "opt+cmd+y"]:
        app.set(SEARCH, text)

        def narrowed() -> bool:
            return find(app, f"role=AXButton;exact={COMMAND} {CUSTOM}") is not None and find(
                app, "role=AXButton;label=Jump to Conversation…") is None

        t.wait(f"search for {text!r} to show the matching command", narrowed, 20)


def help_shows_assignment(t: Row, app: kit.App, keys: str) -> None:
    """Read the same assignment in the Command-slash window and return to the conversation."""
    route = composer.keys(app, "cmd+/")
    t.check("Fabric Help" in route or "taken by the window's views" in route,
            "Command-slash is handled in the test window")

    def visible() -> str | None:
        node = find(app, "id=fabric.shortcut.help.slack.4")
        if node is None:
            return None
        words = kit.tree_texts([node])
        if any(COMMAND in text for text in words) and any(keys in text for text in words):
            return node["path"].split("/")[0]
        return None

    window = t.wait(f"the help panel to show {keys} for Settings", visible, 20)
    nodes = app.tree()
    close = next((node for node in nodes if node.get("subrole") == "AXCloseButton"
                  and node["path"].startswith(window + "/")), None)
    if close is None:
        sheet = app.find(role="AXSheet")
        if sheet:
            close = app.find(role="AXButton", exact="Close", within=sheet["path"])
    t.check(close is not None, "the help dialog has a close button")
    app.press(f"path={close['path']}")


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
    try_refused_and_moved_keys(t, app)
    record(t, app, DEFAULT, "opt+cmd+y")
    assignment(t, app, CUSTOM)
    find_assignment_by_name_and_keys(t, app)
    settings.close_settings(t, app)
    no_settings_key(t, app, "cmd+,")
    help_shows_assignment(t, app, CUSTOM)

    open_preferences(t, app, "opt+cmd+y")
    assignment(t, app, CUSTOM)

    app.quit()
    app = t.launch(agent=False)
    select_room(t, app, name)
    open_preferences(t, app, "opt+cmd+y")
    assignment(t, app, CUSTOM)
    assign_editor_command(t, app, "Restore Defaults…", "8")
    assign_editor_command(t, app, "Restore Defaults", "9")
    app.set(SEARCH, COMMAND)
    editor_key(t, app, "8", current=CUSTOM)
    explanation(t, app, "3 customized commands will return to their defaults.")
    app.wait_for("the Restore Defaults confirmation", 20, role="AXButton", exact="Restore Defaults")
    editor_key(t, app, "9", current=CUSTOM)
    assignment(t, app, DEFAULT)
    settings.close_settings(t, app)
    no_settings_key(t, app, "opt+cmd+y")
    help_shows_assignment(t, app, DEFAULT)

    open_preferences(t, app, "cmd+,")
    assignment(t, app, DEFAULT)
