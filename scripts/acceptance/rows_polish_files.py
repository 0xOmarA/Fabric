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


@kit.row("UX78", "Saving the middle document moves keyboard focus to its own next action", unlocked=True)
def save_focus(t):
    app, proxy, sam, room = media_room(t, choose=True)
    names = ["Appendix A.txt", "Field notes.txt", "Purchase order.txt"]
    for i, name in enumerate(names):
        _, events = share(sam, room, proxy, name, image=False, wait=i==1)
        if i == 1: holding = events
    app.press("role=AXRadioButton;exact=Files")
    app.press("role=AXRadioButton;exact=Documents")
    app.wait_for("the middle document is listed", 18, role="AXButton", label=names[1])
    keys(app, GRID, "down", "down")
    time.sleep(.25)
    capture(app, "document-selected")
    t.note("Selected document and available actions: " + str([(kit.name_of(n), n.get("selected")) for n in app.tree(35) if n["role"] == "AXButton" and (any(name in kit.name_of(n) for name in names) or "Save" in kit.name_of(n))]))
    keys(app, GRID, "tab")
    def responder():
        return json.loads(keys(app, "role=AXWindow", "focus-state"))
    state = responder()
    capture(app, "document-save-focused")
    t.check("Save" in state["label"], "Tab reached the middle document’s Save button: " + str(state))
    keys(app, "role=AXWindow", "space")
    t.wait("Save requested the document", holding[0].is_set, 12)
    after = responder()
    t.check(after["label"] in ("Forward…", "Show in Conversation", "More Actions"), f"the next available action is focused: {after}")
    capture(app, "document-save-in-progress")
    holding[1].set()
    t.wait("the middle document saved", lambda: (t.folder / "choose" / names[1]).exists(), 20)


@kit.row("UX79", "Cancelling the composer, preview and export file panels restores the invoking control", unlocked=True)
def cancelling_panels(t):
    from rows_j2_j4 import EXPORT_BUTTON
    app, proxy, sam, room = media_room(t)
    image_name = "Bed layout.png"
    share(sam, room, proxy, image_name)

    def panel_cycle(host, subject, launch, button, *, after=None):
        keys(app, button, "focus-only")
        launch(True)
        for trial in (1, 2):
            app.wait_for("the attached system file chooser", 15, role="AXButton", exact="Cancel")
            capture(app, subject+f"-chooser-{trial}")
            keys(app, "file-panel", "escape")
            def panel_gone():
                return not app.find(role="AXButton", exact="Cancel")
            time.sleep(.3)
            t.wait("the system chooser closes", panel_gone, 8)
            state = json.loads(keys(app, host, "focus-state"))
            t.check(any(w in state["label"] for w in after), "cancelled " + subject + " returns the keyboard to " + str(state))
            capture(app, subject+"-restored")
            if trial == 1: launch(False)

    add = "role=AXButton;exact=Attach"
    def add_file(first):
        if first:
            app.in_app_menu(add, "Files…", "the composer Add menu")
            return
        app.ax("watch-menu", "Files…", "attachment-menu", backend=backends.IN_APP)
        keys(app, "role=AXWindow", "space")
    panel_cycle("role=AXWindow", "attachment", add_file, add, after=("Attach",))
    files(app, t, image_name)
    app.press("role=AXButton;label="+image_name)
    parts = t.wait("the picture viewer", lambda: media.viewer_parts(app,image_name), 15)
    panel_cycle("role=AXWindow", "preview-save", lambda first: app.press("role=AXButton;exact=Save…") if first else keys(app,"role=AXWindow","space"), "role=AXButton;exact=Save…", after=("Save",))
    app.press("path="+parts["close"]["path"])
    app.menu("Help/"+EXPORT_BUTTON)
    app.wait_for("the Export Logs dialog",15,role="AXButton",exact=EXPORT_BUTTON)
    panel_cycle("window-of:role=AXButton;exact=Export Logs…", "export-logs", lambda first: app.press("role=AXButton;exact="+EXPORT_BUTTON) if first else keys(app,"window-of:role=AXButton;exact=Export Logs…","space"), "role=AXButton;exact="+EXPORT_BUTTON, after=("Export",))
