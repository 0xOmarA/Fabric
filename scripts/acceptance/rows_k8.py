"""K8. Inspect the real window as the sidebar, conversation and profile share the available space."""

import secrets
from typing import Optional, Tuple

import kit
import rows_a16 as a16
import steps
from kit import App, Row, row


WIDE, NARROW = (1280, 800), (960, 700)
Frame = Tuple[float, float, float, float]


def check_layout(t: Row, app: App, name: str, size: Tuple[int, int], profile: Optional[str] = None) -> None:
    """A wide profile docks below the shared header. A narrow one replaces the conversation."""
    width, height = size
    stacked = profile is not None and size == NARROW

    def layout():
        nodes = app.tree()
        window = kit.find_named(nodes, "AXWindow", name)
        if not window or window["frame"][2:] != list(size):
            return None
        inside = window["path"]
        rail = kit.find_named(nodes, "AXGroup", "Navigation", inside)
        rooms = kit.find_named(nodes, "AXTable", "Rooms", inside)
        header = kit.find_named(nodes, "AXGroup", steps.HEADER, inside)
        field = next((n for n in nodes if n["role"] == "AXTextArea" and kit.name_of(n).startswith("Message")
                      and n["path"].startswith(inside + "/")), None)
        body = kit.find_named(nodes, "AXGroup", "Profile", inside)
        if not rail or not rooms or bool(body) != bool(profile):
            return None
        if bool(header) == stacked or bool(field) == stacked:
            return None
        card = None
        if body and profile:
            if not any(profile in kit.name_of(n) for n in nodes if n["path"].startswith(body["path"] + "/")):
                return None
            parent = body["path"].rsplit("/", 1)[0]
            card = next((n for n in nodes if n["path"] == parent and n["role"] == "AXGroup"), None)
            if not card:
                return None
        return window, rail, rooms, header, field, card

    window, rail, rooms, header, field, card = t.wait(f"the layout at {size}, profile {profile}", layout, 15)
    left, top = window["frame"][:2]
    right = left + width - (4 if size == WIDE else 0)
    bottom = top + height - (4 if size == WIDE else 0)

    def rectangle(part: str, frame: Frame, expected: Frame) -> None:
        t.check(all(abs(a - b) <= 2 for a, b in zip(frame, expected)),
                f"{size} {part}: {frame}, expected {expected} within two points")

    rectangle("rail", rail["frame"], (left, top + 40, 70, height - 40))
    x, _, sidebar, _ = rooms["frame"]
    t.check(abs(x - left - 70) <= 2 and abs(sidebar - (290 if size == WIDE else 214)) <= 2,
            f"{size} room list meets the rail and follows the window width ({sidebar} pt)")
    start = x + sidebar
    if card:
        if stacked:
            rectangle("profile", card["frame"], (start, top + 40, right - start, height - 40))
        else:
            rectangle("profile", card["frame"], (right - 366, top + 127, 366, bottom - top - 127))
    if header and field:
        rectangle("header", header["frame"], (start, top + 40, right - start, 87))
        x, y, w, h = field["frame"]
        edge = card["frame"][0] if card else right
        t.check(start <= x < x + w <= edge and top + 127 <= y < y + h <= bottom,
                f"the composer stays inside the visible conversation at {size}")


@row("K8", "The assembled window adapts the conversation and profile to the available width", unlocked=True)
def k8(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    name = f"Layout {secrets.token_hex(2)}"
    steps.open_room(t, app, alice, bob, name)
    words = f"a message to open a profile from {secrets.token_hex(3)}"
    bob.send_text(t.room, words)
    steps.wait_transcript_shows(t, app, name, words, 30)

    for size in (NARROW, WIDE):
        t.note(app.resize(*size))
        check_layout(t, app, name, size)

    # Opening a profile reparents the header and renumbers the transcript. Check the
    # identity on the opened card, which remains stable through the next resize.
    def show_profile(query: str, found: kit.Node) -> None:
        action = next((a for a in found["actions"] if a.startswith("Name:Show Profile")), None)
        if not action:
            raise kit.Fail("the message offers no Show Profile action")
        app.ax("action", query, action)

    kit.act_on_message(app, "Show Profile", lambda: a16.message_cell(app, words), show_profile)
    check_layout(t, app, name, WIDE, bob.user_id)
    t.note(app.resize(*NARROW))
    check_layout(t, app, name, NARROW, bob.user_id)
