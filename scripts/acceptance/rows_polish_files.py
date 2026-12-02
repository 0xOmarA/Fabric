"""File selection and keyboard focus under asynchronous media updates."""
import json
import time

import backends
import kit
import rows_c2 as media
from rows_activity_inbox import capture
from rows_polish_media import media_room, share

def files(app, t, name):
    app.press("role=AXRadioButton;exact=Files")
    return app.wait_for("the file in the Files grid", 20, role="AXButton", label=name)


GRID = "view-id=fabric.files.grid"
WINDOW = "role=AXWindow;label=Photo journal"


def keys(app, where, *tokens):
    return app.ax("keys", where, *tokens, backend=backends.IN_APP).stdout


@kit.row("UX93", "Older media and late thumbnails keep the selected file under Space", unlocked=True)
def grid_updates(t):
    app, proxy, sam, room = media_room(t)
    app.press("role=AXRadioButton;exact=Files")
    names = [f"Bench {i+1}.png" for i in range(5)]
    holds = [share(sam, room, proxy, name, wait=i in (0, 3), size=(50+i*7, 40+i))[1] for i, name in enumerate(names)]
    for name in names: app.wait_for(name, 20, role="AXButton", label=name)
    name = names[2]
    app.press("role=AXButton;label=" + name)
    opened = t.wait("the middle tile opens", lambda: media.viewer_parts(app, name), 15)
    app.press("path=" + opened["close"]["path"])
    keys(app, GRID, "focus-only")
    def selected():
        return next((kit.name_of(n) for n in app.tree(40) if n.get("selected") and any(w in kit.name_of(n) for w in names)), None)
    before = selected() or name
    capture(app, "files-selection-before")
    t.note("Selected grid item: " + str(before))
    for i in range(3):
        share(sam, room, proxy, f"Archived bed {i+1}.png", size=(20+i, 20))
    app.wait_for("the older media arrives", 20, role="AXButton", label="Archived bed 3")
    for i in (3, 0):
        t.wait(f"request for {names[i]}", holds[i][0].is_set, 15)
        holds[i][1].set()
        t.wait(f"thumbnail bytes for {names[i]}", holds[i][2].is_set, 15)
        time.sleep(0.3)
    capture(app, "files-selection-after")
    keys(app, GRID, "space")
    time.sleep(.4)
    capture(app, "files-space-result")
    t.wait("the selected picture opens in Fabric", lambda: media.viewer_parts(app, name), 15)
    capture(app, "files-selection-preview")
    t.check(bool(media.viewer_parts(app, name)), f"Space opened the originally selected file, {name}")
