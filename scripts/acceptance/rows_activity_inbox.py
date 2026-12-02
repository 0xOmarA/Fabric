"""Live Activity acceptance for counts, triage, and retained inbox search."""

import json
import os
from pathlib import Path
import uuid

import kit
import matrix
import rows_b4_b5
import steps


def send(user, room, content, event_type="m.room.message"):
    return user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/{event_type}/{uuid.uuid4().hex}", content)["event_id"]


def capture(app, name):
    path = os.environ.get("FABRIC_ACTIVITY_E2E_DIR")
    if not path:
        return
    shot = app.in_app_picture(name, name, including_sheets=True)
    folder = Path(path)
    folder.mkdir(parents=True, exist_ok=True)
    kit.run(["/usr/bin/sips", "-s", "format", "png", str(shot["path"]), "--out", str(folder / f"{name}.png")], check=True)
    nodes = app.tree(30)
    (folder / f"{name}.json").write_text(json.dumps(nodes, ensure_ascii=False, indent=2))


def activity_tile(app):
    return app.find(role="AXRadioButton", label="Activity")


def feed_rows(app):
    return [node for node in app.tree(30) if node.get("identifier", "").startswith("activity-row-")]


def local_search_field(app):
    return next((node for node in app.tree(30) if node.get("identifier") == "activity-search"), None)


def feed_laid_out(app):
    tree = app.tree(30)
    window = kit.first_match(tree, role="AXWindow")
    heading = kit.first_match(tree, role="AXHeading", label="Activity")
    if not window or not heading or not window.get("frame") or not heading.get("frame"):
        return False
    wx, wy, ww, wh = window["frame"]
    x, y, width, height = heading["frame"]
    return width >= 100 and height >= 18 and wx <= x < wx + ww and wy <= y < wy + wh


def includes(app, expected):
    return all(any(text in kit.name_of(row) for row in feed_rows(app)) for text in expected)


def tab(app, name):
    tree = app.tree(30)
    group = kit.first_match(tree, role="AXTabGroup", exact="Activity views")
    if group:
        return next((node for node in tree if node["path"].startswith(group["path"] + "/")
                     and node["role"] in ("AXRadioButton", "AXButton")
                     and kit.name_of(node).split(",")[0].strip().split("  ")[0] == name), None)
    return None


def press_tab(t, app, name):
    node = t.wait(f"{name} tab under Activity", lambda: tab(app, name), 12)
    app.press(f"path={node['path']}")


def launch(t):
    dark = os.environ.get("FABRIC_ACTIVITY_E2E_THEME", "dark") == "dark"
    args = ["-AppleInterfaceStyle", "Dark"] if dark else ["-NSRequiresAquaSystemAppearance", "YES"]
    return t.launch(agent=False, arguments=args)


@kit.row("V961", "Activity counts messages once while Mentions is a tab and reactions stay quiet", unlocked=True)
def activity_inbox(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    rooms = {}
    for label, direct in (("Release checklist", False), ("Thread planning", False), ("Direct conversation", True)):
        room = bob.create_room(label, invite=[alice.user_id], direct=direct)
        alice.join(room)
        rooms[label] = room
    release, planning, direct = rooms.values()
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [direct]})

    app = launch(t)
    steps.sign_in(t, app, server, alice)
    for label in rooms:
        steps.wait_listed(t, app, label)
    for index in range(400):
        bob.send_text(release, f"Ordinary release note {index:03d}")
    steps.wait_shows_anywhere(t, app, "Ordinary release note 399", timeout=60)
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    t.wait("the Activity feed", lambda: app.find(role="AXTabGroup", exact="Activity views"), 20)
    try:
        t.wait("the Activity heading drawn inside Fabric", lambda: feed_laid_out(app), 10)
    except kit.Fail:
        capture(app, "activity-layout-diagnostic")
        raise
    t.check(not feed_rows(app), "400 ordinary posts leave the Activity inbox empty")
    capture(app, "activity-empty-after-400-posts")

    own = alice.send_text(release, "A release note awaiting a reaction")
    root = alice.send_text(planning, "Own thread root")
    mention = "Review this release for me"
    dm = "Can we coordinate the handoff?"
    thread = "Here is the thread update"
    send(bob, release, {"msgtype": "m.text", "body": mention, "m.mentions": {"user_ids": [alice.user_id]}})
    bob.send_text(direct, dm)
    send(bob, planning, {"msgtype": "m.text", "body": thread, "m.relates_to": {
        "rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root},
    }})
    send(bob, release, {"m.relates_to": {"rel_type": "m.annotation", "event_id": own, "key": "🎉"}}, "m.reaction")
    t.wait("the direct message, mention, thread, and quiet reaction", lambda: includes(app, [mention, dm, thread, "🎉"]), 45)
    t.check(len(feed_rows(app)) == 4, f"four notifications appear in All, found {len(feed_rows(app))}")
    tile = activity_tile(app)
    t.check(tile is not None and "3" in kit.name_of(tile), f"unread badge is 3 with a quiet reaction, reads {tile and kit.name_of(tile)!r}")
    capture(app, "activity-all")
    press_tab(t, app, "Mentions")
    t.wait("Mentions shows only the matching notification", lambda: len(feed_rows(app)) == 1 and includes(app, [mention]), 15)
    tile = activity_tile(app)
    t.check(tile is not None and "3" in kit.name_of(tile), "selecting the Mentions tab does not consume the count")
    capture(app, "activity-mentions")
    app.resize(472, 480)
    t.wait("the Mentions row at minimum width", lambda: feed_laid_out(app) and includes(app, [mention]), 15)
    capture(app, "activity-mentions-minimum")
    original_height = feed_rows(app)[0]["frame"][3]
    for _ in range(9):
        app.menu("View/Bigger")
    t.wait("the Activity row to grow with text size",
           lambda: any(row["frame"][3] > original_height for row in feed_rows(app)), 12)
    capture(app, "activity-mentions-minimum-maximum-type")


@kit.row("V962", "An identified DM appears once and can be read and cleared from Activity", unlocked=True)
def activity_triage(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Direct conversation", invite=[alice.user_id], direct=True)
    alice.join(room)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [room]})
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Direct conversation")
    entered = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={entered['path']}")
    t.wait("the Activity feed before sending", lambda: feed_laid_out(app), 15)
    text = "One DM also mentioning Alice"
    send(bob, room, {"msgtype": "m.text", "body": text, "m.mentions": {"user_ids": [alice.user_id]}})
    try:
        t.wait("one Activity row", lambda: len(feed_rows(app)) == 1 and includes(app, [text]), 30)
    except kit.Fail:
        capture(app, "activity-direct-missing")
        raise
    original = feed_rows(app)[0]["identifier"]
    for name in ("DMs", "Mentions"):
        press_tab(t, app, name)
        t.wait(f"the same single notification in {name}", lambda: len(feed_rows(app)) == 1 and includes(app, [text]), 20)
        t.check(feed_rows(app)[0]["identifier"] == original, f"{name} shows the original occurrence ID")

    def invoke(name):
        node = t.wait(f"notification offering {name}", lambda: next(
            (n for n in feed_rows(app) if n["identifier"] == original and rows_b4_b5.action_name(n, name)), None), 12)
        app.ax("action", f"path={node['path']}", rows_b4_b5.action_name(node, name))

    invoke("Mark as Read")
    changed = t.wait("the shared occurrence to read as read", lambda: next(
        (n for n in feed_rows(app) if n["identifier"] == original and ", Read" in kit.name_of(n)), None), 20)
    t.check("1 unread" not in kit.name_of(changed), "marking read clears the same occurrence from the unread projection")
    capture(app, "activity-mention-read")
    invoke("Clear")
    t.wait("the occurrence to leave the active view", lambda: not feed_rows(app), 20)
    press_tab(t, app, "All")
    t.wait("All to exclude the cleared occurrence", lambda: not includes(app, [text]), 15)
    t.check(feed_laid_out(app), "clearing leaves the Activity feed in its window")
    capture(app, "activity-all-after-clear")


@kit.row("V963", "Activity searches beyond the first page and withdraws a redacted match", unlocked=True)
def activity_retained_search(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Release review", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Release review")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    t.wait("Activity layout", lambda: feed_laid_out(app), 15)

    def mention(body):
        return send(bob, room, {"msgtype": "m.text", "body": body, "m.mentions": {"user_ids": [alice.user_id]}})

    old = "Café handoff review"
    old_event = mention(old)
    t.wait("the original mention arriving live", lambda: includes(app, [old]), 15)
    for start in range(0, 60, 10):
        for index in range(start, start + 10):
            mention(f"Newer review update {index:02d}")
        t.wait("the latest batch arriving live", lambda: includes(app, [f"Newer review update {start + 9:02d}"]), 15)
    t.wait("the newer mentions to fill the first page", lambda: includes(app, ["Newer review update 59"]), 45)
    t.wait("the rail to report all 61 live mentions", lambda: "61" in kit.name_of(activity_tile(app)), 15)
    press_tab(t, app, "DMs")
    t.wait("the empty DMs tab", lambda: not feed_rows(app), 15)
    press_tab(t, app, "Mentions")
    t.wait("the first page of Mentions", lambda: len(feed_rows(app)) == 50 and includes(app, ["Newer review update 59"]), 15)
    capture(app, "activity-search-before")
    t.check(not includes(app, [old]), "the retained old mention begins outside the loaded page")

    app.press("role=AXButton;exact=Search Activity")
    field = t.wait("the Activity search field", lambda: local_search_field(app), 12)
    app.set(f"path={field['path']}", "CAFE HANDOFF")
    t.wait("the accent-insensitive older result", lambda: len(feed_rows(app)) == 1 and includes(app, [old]), 20)
    t.check("61" in kit.name_of(activity_tile(app)), "local search leaves the account-wide unread count at 61")
    capture(app, "activity-search-retained-result")

    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/redact/{matrix.quote(old_event)}/{uuid.uuid4().hex}", {})
    t.wait("the redacted result to leave the search", lambda: not feed_rows(app), 20)
    t.wait("the count to update after redaction", lambda: "60" in kit.name_of(activity_tile(app)), 12)
    t.check(local_search_field(app) is not None, "redaction keeps the current search in view")
    capture(app, "activity-search-after-redaction")


@kit.row("V964", "Only the explicitly enrolled room adds ordinary posts to Activity", unlocked=True)
def activity_room_enrollment(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = launch(t)
    rule = "/_matrix/client/v3/pushrules/global/underride/.m.rule.message"
    alice.call("PUT", f"{rule}/actions", {"actions": ["notify"]})
    alice.call("PUT", f"{rule}/enabled", {"enabled": True})
    steps.sign_in(t, app, server, alice)

    elsewhere_name = "Routine requests"
    other = bob.create_room(elsewhere_name, invite=[alice.user_id])
    alice.join(other)
    steps.wait_listed(t, app, elsewhere_name)
    release = steps.open_room(t, app, alice, bob, "Release checklist")
    bell = "role=AXButton;label=Notifications"
    app.wait_for("the conversation notification menu", 15, role="AXButton", label="Notifications")
    app.in_app_built_menu(bell, "Show all new posts in Activity", "room notification menu")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    t.wait("Activity layout", lambda: feed_laid_out(app), 15)
    bob.send_text(other, "Ordinary update in the nonenrolled room")
    bob.send_text(release, "Ordinary update in the enrolled room")
    t.wait("the enrolled room post", lambda: includes(app, ["Ordinary update in the enrolled room"]), 20)
    t.check(len(feed_rows(app)) == 1, "only the explicitly enrolled room contributes an Activity row")
    t.check(not includes(app, ["Ordinary update in the nonenrolled room"]), "the account-wide push default does not enroll another room")
    capture(app, "activity-room-enrollment")


@kit.row("V965", "Activity bulk selection keeps unloaded rows checked and excludes a later arrival", unlocked=True)
def activity_frozen_bulk_selection(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Handoff review", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Handoff review")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    t.wait("Activity layout", lambda: feed_laid_out(app), 15)

    def mention(body):
        return send(bob, room, {"msgtype": "m.text", "body": body, "m.mentions": {"user_ids": [alice.user_id]}})

    for start in range(0, 56, 8):
        for index in range(start, start + 8):
            mention(f"Bulk review update {index:02d}")
        t.wait("the next block of live mentions", lambda: includes(app, [f"Bulk review update {start + 7:02d}"]), 15)
    t.wait("the rail to report 56 live mentions", lambda: "56" in kit.name_of(activity_tile(app)), 15)
    press_tab(t, app, "DMs")
    t.wait("the empty DMs tab", lambda: not feed_rows(app), 15)
    press_tab(t, app, "Mentions")
    t.wait("one page of the matching set", lambda: len(feed_rows(app)) == 50, 15)
    app.press("role=AXCheckBox;exact=Select this page")
    expand = app.wait_for("the select-all offer", 12, role="AXButton", label="Select all 56")
    app.press(f"path={expand['path']}")
    app.wait_for("all 56 matching rows to be checked", 15, role="AXStaticText", label="56 selected")
    capture(app, "activity-bulk-expanded")

    keep = "Bulk review update 55"
    row = t.wait("the selected row to leave intact", lambda: next(
        (node for node in feed_rows(app) if keep in kit.name_of(node) and rows_b4_b5.action_name(node, "Deselect notification")), None), 12)
    app.ax("action", f"path={row['path']}", rows_b4_b5.action_name(row, "Deselect notification"))
    app.wait_for("55 rows still selected across both pages", 12, role="AXStaticText", label="55 selected")
    late = "A new personal mention after expanding the selection"
    mention(late)
    t.wait("the late mention and 57 unread", lambda: includes(app, [late]) and "57" in kit.name_of(activity_tile(app)), 20)
    app.wait_for("the selection to stay at 55", 12, role="AXStaticText", label="55 selected")
    app.press("role=AXButton;exact=Clear")
    t.wait("only the deselected item and late mention to remain", lambda: len(feed_rows(app)) == 2 and includes(app, [keep, late]), 20)
    t.check(all(", 1 unread" in kit.name_of(node) for node in feed_rows(app)), "both surviving mentions remain unread")
    capture(app, "activity-bulk-after-clear")


@kit.row("V966", "Activity removes a blocked sender from a muted room", unlocked=True)
def activity_mute_and_block(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Muted release room", invite=[alice.user_id])
    alice.join(room)
    rule = f"/_matrix/client/v3/pushrules/global/override/{matrix.quote(room)}"
    alice.call("PUT", rule, {"conditions": [{"kind": "event_match", "key": "room_id", "pattern": room}], "actions": []})
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Muted release room")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    t.wait("Activity layout", lambda: feed_laid_out(app), 15)

    root = alice.send_text(room, "My root before the muted replies")
    bob.send_text(room, "Ordinary post in the muted room")
    send(bob, room, {"msgtype": "m.text", "body": "Broadcast in the muted room", "m.mentions": {"room": True}})
    mention = "A personal mention in the muted room"
    reply = "A reply to the account’s own thread"
    send(bob, room, {"msgtype": "m.text", "body": mention, "m.mentions": {"user_ids": [alice.user_id]}})
    send(bob, room, {"msgtype": "m.text", "body": reply, "m.relates_to": {
        "rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root},
    }})
    t.wait("the personal mention and followed reply", lambda: includes(app, [mention, reply]), 25)
    t.check(len(feed_rows(app)) == 2, "mute excludes routine traffic and broadcasts while keeping intentional notifications")
    capture(app, "activity-muted-room")

    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.ignored_user_list",
               {"ignored_users": {bob.user_id: {}}})
    t.wait("both rows to leave after blocking the sender", lambda: not feed_rows(app), 20)
    t.wait("the Activity badge to clear", lambda: kit.name_of(activity_tile(app)) == "Activity", 15)
    capture(app, "activity-blocked-sender")
