"""B54N drives default navigation shortcuts inside a test copy's window."""

import backends
import kit
import steps
from kit import Fail, row


def press_keys(app: kit.App, focused: str, *keys: str) -> str:
    """Delivers keys through the test copy's own driver and reads who took the keyboard."""
    result = app.ax("keys", focused, *keys, backend=backends.IN_APP, check=False)
    if result.returncode:
        raise Fail(f"Navigation keys {keys} failed: {(result.stderr or result.stdout).strip()}")
    label = "navigation keys delivered inside the copy's window"
    if label not in app.row.in_app_steps:
        app.row.in_app_steps.append(label)
    return result.stdout


def message_box(room: str) -> str:
    """Where a person's key press goes while the conversation `room` is open: the window's current first responder
    (the driver's window target), as K23 sends its keys. The navigation shortcuts are the window's, wherever the
    keyboard is; after a conversation is opened from the list the keyboard is in the list, not the message box (the
    lander's walk of 1b5d9cd66c, 2026-11-27: real Command-K and "orchard" posted to the copy filled the switcher),
    and the copy's own driver could not move it into the box ("the window would not give the keyboard to the
    element's view"). The outside wait before each call (`steps.wait_open`) proves which conversation is open."""
    return "role=AXWindow"


@row("B54N", "Navigation keys focus the switcher, travel through history, and open DMs and Activity", unlocked=True)
def navigation_shortcuts(t: kit.Row) -> None:
    """Checks the destination, the search field's input, and each chosen navigation view."""
    server = t.server()
    reader, writer = server.register("reader"), server.register("writer")
    app = t.launch()
    steps.sign_in(t, app, server, reader)
    first, second = "Navigation Orchard", "Navigation Station"
    steps.open_room(t, app, reader, writer, first)
    steps.open_room(t, app, reader, writer, second)

    focused = press_keys(app, message_box(second), "cmd+k", "text:orchard")
    t.check("keyboard: SearchTokenFieldEditor" in focused, "Command-K gave keyboard focus to the switcher")
    t.wait("the switcher received the next typed characters", lambda: search_value(app) == "orchard", 10)
    # B-132: the matching conversation is the switcher's first, highlighted row, so Return opens it (not a search).
    press_keys(app, "role=AXTextField;label=fabric.toolbar.search", "return")
    steps.wait_open(t, app, first)
    t.note("Return in the switcher opened the matching conversation “Navigation Orchard”")

    press_keys(app, message_box(first), "cmd+[")
    steps.wait_open(t, app, second)
    t.note("Command-Left Bracket opened the previous conversation")
    press_keys(app, message_box(second), "cmd+]")
    steps.wait_open(t, app, first)
    t.note("Command-Right Bracket returned to the next conversation")

    press_keys(app, message_box(first), "cmd+shift+k")
    app.wait_for("the DMs view", role="AXStaticText", label="Direct messages")
    t.note("Command-Shift-K opened DMs")
    # The empty DM view has no conversation editor. Use the toolbar field as a real keyboard target.
    press_keys(app, "role=AXTextField;label=fabric.toolbar.search", "cmd+shift+m")
    app.wait_for("the Activity tab strip", role="AXTabGroup", exact="Activity views")
    t.note("Command-Shift-M opened Activity")
    press_keys(app, "role=AXTextField;label=fabric.toolbar.search", "ctrl+1")
    t.wait("Control-1 returns Home", lambda: str((app.find(role="AXRadioButton", exact="Home") or {}).get("value")) == "1", 10)
    press_keys(app, "role=AXWindow", "ctrl+2")
    app.wait_for("Control-2 opened DMs", role="AXStaticText", label="Direct messages")
    press_keys(app, "role=AXTextField;label=fabric.toolbar.search", "ctrl+3")
    app.wait_for("Control-3 opened Activity", role="AXTabGroup", exact="Activity views")


def search_value(app: kit.App) -> str:
    """Reads the toolbar field while its own editor has the keyboard."""
    field = app.find(role="AXTextField", label="fabric.toolbar.search")
    return (field or {}).get("value", "")
