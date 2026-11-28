"""R7, the owner's report of 2026-11-17 ("Asking your devices for this message's key" all over the app), as a real-app
row: history from before a new Mac, and a message whose key never reaches it.

What checks it from outside the app:

- the sender is a matrix-nio peer (vodozemac underneath) that writes in an encrypted room, as in D5; its sync key
  delivery (`ext_sync_send_withheld`, Tests/Peers/sync) sends one later message whose key it keeps from the new Mac;
- alice's first Mac sets up recovery and the key backup through the window (D5's steps), so the account has key storage
  and the backup holds the old messages' keys; that Mac is then quit, so no other device of hers can answer;
- a second Mac on a fresh data folder signs in: its window is read as assistive tools read it.

What the row says the window shows:

1. every old message of the conversation reads "Unable to decrypt · Sent before this Mac" or, while something under way
   may still bring its key, "Waiting for this message"; no row ever says it is asking devices for a key;
2. one line, under the newest of them, reads "Your key backup may have the keys for messages from before you signed in
   on this Mac." with Restore from Recovery Key…, which opens the Enter Recovery Key sheet over the main window, not
   Settings (a control of one name does one thing wherever it stands, the lead's decision of 2026-11-18);
3. the later message reads "Unable to decrypt · Key not received" with Why?; Why? opens a popover holding "This Mac
   hasn't received this message's key." and the one fix, Restore from Recovery Key…, which opens Settings too;
4. entering the recovery key there restores the old messages, and the line under them goes.

Weak points: the row reads words and controls, not pixels, so where the line is drawn is the window tests' to check
(UndecryptableRowTests); "never says asking" is sampled at each reading, not at every frame.
"""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List, Optional

import kit
import rows_d5 as d5
import steps
from kit import Fail, Row, row

HISTORY_LINE = "Your key backup may have the keys for messages from before you signed in on this Mac."
RESTORE = "Restore from Recovery Key…"
WHY_SENTENCE = "This Mac hasn't received this message's key."
BEFORE = "Unable to decrypt · Sent before this Mac"
NOT_RECEIVED = "Unable to decrypt · Key not received"
WAITING = "Waiting for this message"


def cell_words(app: kit.App) -> List[str]:
    """The words of every timeline cell, in order."""
    return [d5.words(c) for c in d5.timeline_cells(app)]


def asking_anywhere(app: kit.App) -> List[str]:
    """Every text in the window that says a key is being asked for (the words the report was about)."""
    return [x for x in app.texts() if "Asking your" in x or "for this message's key…" in x]


def window_holding(app: kit.App, text: str) -> Optional[str]:
    """The path of the top-level window that holds an element with `text` in its title, description or value."""
    tree = app.tree()
    for window in (n for n in tree if n["path"].count("/") == 0):
        prefix = window["path"] + "/"
        if any(n["path"].startswith(prefix) and text in d5.words(n) for n in tree):
            return window["path"]
    return None


def named_within(app: kit.App, title: str, role: str, scope: str) -> Optional[Dict[str, Any]]:
    """The first element of `role` inside `scope` (a path) whose title or description is exactly `title`."""
    for node in app.tree():
        if node["role"] == role and node["path"].startswith(scope + "/") and title in (node.get("title"), node.get("description")):
            return node
    return None


def main_window(app: kit.App) -> Optional[str]:
    """The main window's path: the one that holds the rail's Home tab."""
    return next((n["path"].split("/")[0] for n in app.tree() if n["role"] == "AXRadioButton" and "Home" in d5.words(n)), None)


@row("R7", "History from before this Mac says so once with Restore from Recovery Key…, never that keys are asked for; "
           "Why? holds the one fix", unlocked=True)
def r7(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    host = d5.NioHost(t)
    bobs = host.open(bob, device_name="bob's nio")

    # The first Mac: a conversation with two of bob's messages, recovery and the key backup set up through the window.
    app = t.launch(agent=False)
    mac = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, mac), 90)
    name = f"History {secrets.token_hex(2)}"
    room = bobs.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    alice.join(room)
    t.wait("bob's nio to know the Mac's device",
           lambda: mac in bobs.call("ext_ei_nio_track", user=alice.user_id)["devices"], 90, interval=1)
    old = [f"before the new Mac {secrets.token_hex(4)}" for _ in range(2)]
    for text in old:
        bobs.call("send_text", room=room, body=text)
    d5.open_encryption(t, app)
    d5.press_titled(t, app, "Set Up Recovery…", 120, role="AXButton")
    t.wait("the Set up recovery sheet", lambda: d5.sheet_path(app), 30)
    d5.press_titled(t, app, "Continue", 30, role="AXButton", within="sheet")

    def key_or_password() -> Optional[str]:
        shown = d5.shown_recovery_key(app)
        if shown:
            return shown
        d5.answer_password_if_asked(t, app, alice)
        return None

    recovery_key = t.wait("the recovery key in the status strip", key_or_password, 180, interval=1)
    last_group = t.wait("the last-group field under the key", lambda: d5.last_group_field(app), 30)
    app.set(f"path={last_group['path']}", recovery_key.split()[-1])
    d5.press_titled(t, app, "I Saved It", 30, role="AXButton", within="settings")
    d5.press_titled(t, app, "Done", 30, role="AXButton", within="settings")
    box = t.wait("the Back up message keys checkbox", lambda: d5.node_titled(app, "Back up message keys", "AXCheckBox"), 60)
    if str(box.get("value")) in ("0", ""):
        app.press(f"path={box['path']}")
    sessions = {e["content"]["session_id"] for e in d5.events_of(alice, room, bob.user_id) if e.get("type") == "m.room.encrypted"}

    def backed_up() -> bool:
        try:
            version = alice.call("GET", "/_matrix/client/v3/room_keys/version")["version"]
        except Exception:
            return False
        return sessions <= set(d5.backup_sessions(alice, version).get(room, {}))

    t.wait("the key backup to hold the conversation's keys", backed_up, 180, interval=2)
    d5.close_settings(t, app)
    app.quit()
    t.note("alice's first Mac set up recovery and the key backup, which holds bob's two messages' keys, and was quit")

    # The second Mac: the old messages say so, once, with the backup's fix; nothing says keys are being asked for.
    t.new_root()
    second = t.launch(agent=False)
    new_device = steps.sign_in(t, second, server, alice)
    d5.open_room(t, second, name)
    t.wait("the old messages to read as unreadable", lambda: len(d5.unreadable_cells(second)) >= 2, 90)
    t.wait("the line about messages from before this Mac", lambda: any(HISTORY_LINE in w for w in cell_words(second)), 60)
    words = cell_words(second)
    old_cells = [w for w in words if BEFORE in w or WAITING in w]
    lines = [w for w in words if HISTORY_LINE in w]
    t.check(len(old_cells) >= 2 and not any(text in " ".join(words) for text in old),
            f"both old messages read “{BEFORE}” or “{WAITING}”, their text not shown: {old_cells}")
    t.check(len(lines) == 1 and (lines[0] == old_cells[-1] if old_cells else False),
            f"one line “{HISTORY_LINE}”, on the newest old message's row, not on every row ({len(lines)} found)")
    t.check(not asking_anywhere(second), f"no text in the window says keys are being asked for: {asking_anywhere(second)}")
    window = main_window(second) or ""
    fix = t.wait(f"“{RESTORE}” beside the line", lambda: named_within(second, RESTORE, "AXButton", window), 30)
    d5.press_path(t, second, fix["path"], RESTORE)
    t.wait("the Enter recovery key sheet over the main window", lambda: d5.secure_field_in_sheet(second), 30)
    t.check(d5.settings_window(second) is None,
            f"“{RESTORE}” under the old messages opened the recovery key's sheet over the window, and Settings stayed closed")
    d5.press_titled(t, second, "Cancel", 30, role="AXButton", within="sheet")
    t.wait("the sheet to close on Cancel", lambda: d5.sheet_path(second) is None, 30)
    t.check(d5.settings_window(second) is None, "Cancel opened nothing")

    # A later message whose key bob's nio keeps from the new Mac: Why? holds the sentence and the one fix.
    late = f"after the new Mac {secrets.token_hex(4)}"
    bobs.call("ext_sync_send_withheld", room=room, count=1, bodies=[late], user_id=alice.user_id, device_id=new_device)
    t.wait(f"the later message to read “{NOT_RECEIVED}”", lambda: any(NOT_RECEIVED in w for w in cell_words(second)), 120)
    t.check(not asking_anywhere(second), f"still no text says keys are being asked for: {asking_anywhere(second)}")
    why = t.wait("Why? on the later message", lambda: named_within(second, "Why?", "AXButton", main_window(second) or ""), 30)
    d5.press_path(t, second, why["path"], "Why?")
    popover = t.wait("the Why? popover", lambda: window_holding(second, WHY_SENTENCE), 30)
    popover_fix = named_within(second, RESTORE, "AXButton", popover)
    t.check(popover_fix is not None, f"the popover holds “{WHY_SENTENCE}…” and one fix, “{RESTORE}”")
    d5.press_path(t, second, popover_fix["path"], RESTORE)

    # The fix works: Why?'s Restore from Recovery Key… opens the same sheet over the window, the recovery key restores the
    # old messages, the result shows in a sheet over the same window (C-429: no longer in Settings), and the line under
    # them goes.
    t.wait("the Enter recovery key sheet over the main window, from Why?", lambda: d5.secure_field_in_sheet(second), 30)
    t.check(d5.settings_window(second) is None, "Why?'s fix opened the sheet over the window, not Settings")
    field = t.wait("the Recovery key field", lambda: d5.secure_field_in_sheet(second), 30)
    second.set(f"path={field['path']}", recovery_key)
    d5.press_titled(t, second, "Continue", 30, role="AXButton", within="sheet")
    accepted = t.wait("the result of entering the recovery key", lambda: next(
        (x for x in ("Your recovery key was accepted.", "Your backup key was accepted.", "That does not open",
                     "That is not a recovery key", "Something went wrong") if steps.shows_anywhere(second, x)), None), 180)
    t.check("accepted" in accepted, f"after Enter Recovery Key… the strip says “{accepted}…”")
    t.check(d5.settings_window(second) is None, "the result shows over the main window, and Settings stays closed")
    d5.press_titled(t, second, "Done", 30, role="AXButton", within="sheet")
    for text in old:
        started = time.monotonic()
        t.wait(f"“{text}” in the timeline", lambda: d5.timeline_shows(second, text), 180)
        t.note(f"the restore showed “{text}” {time.monotonic() - started:.1f} s after the key")
    t.wait("the line about messages from before this Mac to go", lambda: not any(HISTORY_LINE in w for w in cell_words(second)), 60)
    t.check(not asking_anywhere(second), "after the restore, nothing in the window says keys are being asked for")
