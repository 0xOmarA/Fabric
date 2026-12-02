"""Channel identity, order and keyboard navigation through a cancelled drag and an incoming reorder."""
import json
import time

import backends
import kit
import steps
from rows_activity_inbox import capture
from rows_b16_b17 import put_tag, tags

TABLE = "role=AXTable;label=Rooms"
WINDOW = "role=AXWindow"


def favourites(t, count):
    server = t.server()
    alice, sam = server.register("alice"), server.register("sam")
    names = [f"Orchard plot {i+1:02}" for i in range(count)]
    rooms = []
    for i, name in enumerate(names):
        room = sam.create_room(name, invite=[alice.user_id])
        alice.join(room)
        put_tag(alice, room, "m.favourite", {"order": (i+1)/(count+1)})
        rooms.append(room)
    app = t.launch(agent=False, attention="attended")
    steps.sign_in(t, app, server, alice)
    app.resize(920, 530)
    steps.wait_listed(t, app, names[1])
    return app, alice, sam, names, rooms


def sidebar_row(app, name):
    tree = app.tree(40)
    table = next(n for n in tree if n["role"] == "AXTable" and kit.name_of(n) == "Rooms")
    node = next((n for n in tree if n["path"].startswith(table["path"]+"/") and n["role"] == "AXCell" and name in kit.name_of(n)), None)
    if node:
        return int(node["path"][len(table["path"])+1:].split("/")[0]), node


@kit.row("UX75", "Cancelling a favourite drag clears the insertion line and returns to the lifted room", unlocked=True)
def cancelled_channel_drag(t):
    app, alice, _, names, rooms = favourites(t, 32)
    app.select("role=AXCell;label=" + names[1])
    steps.wait_open(t, app, names[1])
    before = [tags(alice, room) for room in rooms]
    def drag(phase, index=-1):
        return app.ax("list-drag", TABLE, phase, str(index), backend=backends.IN_APP).stdout.strip()
    for reason in ("escape", "outside"):
        row, _ = sidebar_row(app, names[1])
        app.ax("keys", TABLE, "focus-only", backend=backends.IN_APP)
        t.check(drag("begin", row) == rooms[1], "the drag started with the second favourite")
        t.check(drag("move", row+23) == "move", "a drop near the far end of Favourites is valid")
        t.check(drag("feedback") == "line", "a live insertion line is visible beyond the original viewport")
        capture(app, "favourite-drag-"+reason)
        if reason == "escape":
            app.ax("keys", TABLE, "escape", backend=backends.IN_APP)
        else:
            drag("cancel")
        t.check(drag("feedback") == "hidden", "the insertion line disappears on "+reason)
        time.sleep(.25)
        capture(app, "favourite-cancel-"+reason)
        focus = json.loads(app.ax("keys", WINDOW, "focus-state", backend=backends.IN_APP).stdout)
        t.check(focus["label"] == "Rooms", "keyboard focus returns to Rooms")
        app.ax("keys", WINDOW, "down", "return", backend=backends.IN_APP)
        steps.wait_open(t, app, names[2])
        t.check(sidebar_row(app,names[1])[0] + 1 == sidebar_row(app,names[2])[0], "the original neighbours remain together")
    t.check([tags(alice, room) for room in rooms] == before, "all 32 server-side favourite positions are unchanged")


@kit.row("UX92", "Incoming room activity and a simultaneous reorder do not retarget a held click", unlocked=True)
def hold_room(t):
    app, alice, sam, names, rooms = favourites(t, 5)
    app.select("role=AXCell;label=" + names[0])
    steps.wait_open(t, app, names[0])
    source, node = sidebar_row(app, names[2])
    window = next(n for n in app.tree(12) if n["role"] == "AXWindow")
    x,y,w,h = node["frame"]
    point = f"{x+w/2-window['frame'][0]},{y+h/2-window['frame'][1]}"
    capture(app, "channel-press-before")
    app.ax("mouse-down", WINDOW, "--at", point)
    try:
        sam.send_text(rooms[4], "New note on the orchard while the mouse is held")
        put_tag(alice, rooms[4], "m.favourite", {"order": .01})
        time.sleep(.85)
    finally:
        app.ax("mouse-up", WINDOW, "--at", point)
    def reordered():
        moved = sidebar_row(app, names[4])
        intended = sidebar_row(app, names[2])
        return moved and intended and moved[0] < source < intended[0]
    t.wait("the room that received the new post moves above the pressed row", reordered, 18)
    chosen = next((name for name in names if steps.header_title(app.tree(),name)),None)
    capture(app, "channel-press-after")
    t.check(chosen == names[2], "the release opened the originally pressed room: " + str(chosen))
