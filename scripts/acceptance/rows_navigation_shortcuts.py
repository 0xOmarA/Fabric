"""B54N drives five default Slack navigation shortcuts inside a test copy's window."""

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
    """The composer of the currently open conversation."""
    return f"role=AXTextArea;label=Message {room}"


@row("B54N", "Slack navigation keys focus the switcher, travel through history, and open DMs and Mentions", unlocked=True)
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
    search = app.find(subrole="AXSearchField")
    t.check(bool(search and search.get("value") == "orchard"), "the switcher received the next typed characters")

    press_keys(app, message_box(second), "cmd+[")
    steps.wait_open(t, app, first)
    t.note("Command-Left Bracket opened the previous conversation")
    press_keys(app, message_box(first), "cmd+]")
    steps.wait_open(t, app, second)
    t.note("Command-Right Bracket returned to the next conversation")

    press_keys(app, message_box(second), "cmd+shift+k")
    t.wait("the DMs rail tab selected", lambda: rail_tab_selected(app, "DMs"), 10)
    t.note("Command-Shift-K opened DMs")
    press_keys(app, message_box(second), "cmd+shift+m")
    app.wait_for("the account's Mentions list", role="AXTable", label="Mentions")
    t.note("Command-Shift-M opened Mentions")


def rail_tab_selected(app: kit.App, name: str) -> bool:
    """Reads the selected state from the rail's radio button."""
    tile = app.find(role="AXRadioButton", exact=name)
    return bool(tile and (tile.get("selected") or str(tile.get("value")) == "1"))
