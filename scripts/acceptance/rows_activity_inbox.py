"""Live Activity acceptance for counts, triage, and retained inbox search."""

import json
import os
from pathlib import Path
import uuid

import backends
import kit
import matrix
import rows_a6
import rows_a17
import rows_b4_b5
import rows_d7
import rows_h
from rows_k7 import Picture, inside
from rows_k25 import relative
import steps


def send(user, room, content, event_type="m.room.message"):
    return user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/{event_type}/{uuid.uuid4().hex}", content)["event_id"]


def capture(app, name, *, window_of=None, measure=False):
    path = os.environ.get("FABRIC_ACTIVITY_E2E_DIR")
    if not (path or measure):
        return
    shot = app.in_app_picture(name, name, including_sheets=window_of is None, window_of=window_of)
    if path:
        folder = Path(path)
        folder.mkdir(parents=True, exist_ok=True)
        kit.run(["/usr/bin/sips", "-s", "format", "png", str(shot["path"]), "--out", str(folder / f"{name}.png")], check=True)
        nodes = app.tree(30)
        (folder / f"{name}.json").write_text(json.dumps(nodes, ensure_ascii=False, indent=2))
    return Path(shot["path"])


def activity_tile(app):
    return app.find(role="AXRadioButton", label="Activity")


def feed_rows(app):
    return [node for node in app.tree(30) if node.get("identifier", "").startswith("activity-row-")]


def viewport_of(app, row):
    return next((node for node in reversed(app.tree(30)) if node["role"] == "AXScrollArea" and
                 row["path"].startswith(node["path"] + "/")), None)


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


def row_action(t, app, text, action):
    row = t.wait(f"{action} on the row containing {text}", lambda: next(
        (node for node in feed_rows(app) if text in kit.name_of(node) and rows_b4_b5.action_name(node, action)), None), 15)
    app.ax("action", f"id={row['identifier']}", rows_b4_b5.action_name(row, action))


def launch(t, attention="idle", env=None):
    dark = os.environ.get("FABRIC_ACTIVITY_E2E_THEME", "dark") == "dark"
    args = ["-AppleInterfaceStyle", "Dark"] if dark else ["-NSRequiresAquaSystemAppearance", "YES"]
    return t.launch(agent=False, arguments=args, attention=attention, extra_env=env)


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

    second_name = "Release checklist follow-up"
    second = bob.create_room(second_name, invite=[alice.user_id])
    alice.join(second)
    send(bob, second, {"msgtype": "m.text", "body": "Follow-up review", "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("the second same-prefix room at maximum size", lambda: includes(app, [second_name]), 30)
    capture(app, "activity-source-identity-maximum-type")
    app.resize(1280, 800)
    capture(app, "activity-source-max-wide")
    app.resize(472, 480)
    app.menu("View/Actual Size")
    t.wait("both rooms at standard text size",
           lambda: includes(app, ["Release checklist", second_name])
           and all(row["frame"][3] < 210 for row in feed_rows(app)), 15)
    capture(app, "activity-source-identity-standard-type")
    app.resize(1280, 800)
    press_tab(t, app, "Threads")
    app.resize(472, 480)
    t.wait("Threads remains wholly available at minimum width", lambda: tab(app, "Threads"), 15)
    capture(app, "activity-threads-minimum")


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

    with fixture_database(t, "inbox.sqlite") as db:
        db.execute("CREATE TRIGGER refuse_read BEFORE INSERT ON command BEGIN SELECT RAISE(ABORT,'fixture refusal'); END")
        db.commit()
        try:
            invoke("Mark as Read")
            app.wait_for("the read failure", 12, role="AXStaticText", label="Couldn’t change the read status")
            t.check(any(n["identifier"] == original and "1 unread" in kit.name_of(n) for n in feed_rows(app)),
                    "a failed read restores the unread notification")
        finally:
            db.execute("DROP TRIGGER refuse_read")
    app.press("role=AXButton;exact=Try Again")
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
    for index in range(60):
        mention(f"Newer review update {index:02d}")
    t.wait("the newer mentions to fill the first page", lambda: includes(app, ["Newer review update 59"]), 45)
    t.wait("the rail to report all 61 mentions, including any recovered gap", lambda: kit.name_of(activity_tile(app)) ==
           "Activity, 61 unread notifications", 25)
    press_tab(t, app, "DMs")
    t.wait("the empty DMs tab", lambda: not feed_rows(app), 15)
    press_tab(t, app, "Mentions")
    t.wait("the first page of Mentions", lambda: len(feed_rows(app)) == 50 and includes(app, ["Newer review update 59"]), 15)
    capture(app, "activity-search-before")
    t.check(not includes(app, [old]), "the retained old mention begins outside the loaded page")

    app.press("role=AXButton;exact=Search activity")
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
    for index in (55, 54):
        row_action(t, app, f"Bulk review update {index:02d}", "Select notification")
    viewport = viewport_of(app, feed_rows(app)[0])
    app.scroll(f"path={viewport['path']}", by=1800, times=5)
    t.wait("the second page is loaded", lambda: includes(app, ["Bulk review update 00"]), 20)
    app.scroll(f"path={viewport['path']}", by=1800, times=4)
    for index in (2, 1, 0):
        row_action(t, app, f"Bulk review update {index:02d}", "Select notification")
    app.wait_for("five selected across both pages", 12, role="AXStaticText", label="5 items selected on page.")
    capture(app, "activity-five-across-pages")
    app.in_app_step("keys", "role=AXTable;label=Activity notifications", "deselect all notifications", "escape")
    capture(app, "activity-full-mentions-footer")
    press_tab(t, app, "DMs")
    press_tab(t, app, "Mentions")
    app.wait_for("the first page can be selected again", 12, role="AXCheckBox", exact="Select 50")
    app.press("role=AXCheckBox;exact=Select 50")
    expand = app.wait_for("the select-all offer", 12, role="AXButton", label="Select all 56")
    app.press(f"path={expand['path']}")
    app.wait_for("all 56 matching rows to be checked", 15, role="AXStaticText", label="56 items selected on page.")
    capture(app, "activity-bulk-expanded")

    keep = "Bulk review update 55"
    row = t.wait("the selected row to leave intact", lambda: next(
        (node for node in feed_rows(app) if keep in kit.name_of(node) and rows_b4_b5.action_name(node, "Deselect notification")), None), 12)
    app.ax("action", f"path={row['path']}", rows_b4_b5.action_name(row, "Deselect notification"))
    app.wait_for("55 rows still selected across both pages", 12, role="AXStaticText", label="55 items selected on page.")
    late = "A new personal mention after expanding the selection"
    mention(late)
    t.wait("the late mention and 57 unread", lambda: includes(app, [late]) and "57" in kit.name_of(activity_tile(app)), 20)
    app.wait_for("the selection to stay at 55", 12, role="AXStaticText", label="55 items selected on page.")
    app.press("role=AXButton;exact=Clear selected")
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


@kit.row("V967", "Activity recognizes intentional mentions, permitted broadcasts, and keywords", unlocked=True)
def activity_mention_reasons(t):
    server = t.server()
    alice, bob, charlie = (server.register(name) for name in ("alice", "bob", "charlie"))
    room = bob.create_room("Release mentions", invite=[alice.user_id, charlie.user_id])
    alice.join(room)
    charlie.join(room)
    alice.call("PUT", "/_matrix/client/v3/pushrules/global/content/release-keyword", {
        "pattern": "bluewater", "actions": ["notify", {"set_tweak": "highlight", "value": True}],
    })
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Release mentions")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    t.wait("Activity layout", lambda: feed_laid_out(app), 15)

    original = alice.send_text(room, "My earlier bluewater note")
    personal = "A direct request for Alice"
    broadcast = "A broadcast by the room owner"
    keyword = "The bluewater keyword appears here"
    unauthorized = "An ordinary member tries a room broadcast"
    quote = "Forwarding the earlier wording"
    send(bob, room, {"msgtype": "m.text", "body": personal, "m.mentions": {"user_ids": [alice.user_id]}})
    send(bob, room, {"msgtype": "m.text", "body": broadcast, "m.mentions": {"room": True}})
    send(charlie, room, {"msgtype": "m.text", "body": unauthorized, "m.mentions": {"room": True}})
    send(bob, room, {"msgtype": "m.text", "body": f"> <{alice.user_id}> My earlier bluewater note\n\n{quote}",
                     "m.relates_to": {"m.in_reply_to": {"event_id": original}}})
    code = "Example code, with no authored keyword"
    send(bob, room, {"msgtype": "m.text", "body": f"\x60\x60\x60\nbluewater\n\x60\x60\x60\n\n{code}",
                     "format": "org.matrix.custom.html", "formatted_body": f"<pre><code>bluewater</code></pre><p>{code}</p>"})
    bob.send_text(room, keyword)
    t.wait("the intentional personal mention, permitted broadcast, and keyword",
           lambda: includes(app, [personal, broadcast, keyword]), 25)
    capture(app, "activity-mention-reasons")
    t.check(not includes(app, [unauthorized]), "an unauthorized broadcast does not enter the inbox")
    t.check(not includes(app, [quote]), "the quoted keyword and user ID do not enter the inbox")
    t.check(not includes(app, [code]), "code bodies do not act as authored keyword or mention text")
    t.check(len(feed_rows(app)) == 3, "exactly three eligible mention sources enter the inbox")


@kit.row("V968", "Activity separates overlapping counts and uses a dot for unnumbered thread replies", unlocked=True)
def activity_grouped_badges(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Followed release thread", invite=[alice.user_id])
    direct = bob.create_room("Release direct conversation", invite=[alice.user_id], direct=True)
    alice.join(room)
    alice.join(direct)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [direct]})
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Followed release thread")
    steps.wait_listed(t, app, "Release direct conversation")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    t.wait("Activity layout", lambda: feed_laid_out(app), 15)

    root = alice.send_text(room, "Thread root for this release")

    def reply(body, addressing=False):
        content = {"msgtype": "m.text", "body": body, "m.relates_to": {
            "rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root},
        }}
        if addressing:
            content["m.mentions"] = {"user_ids": [alice.user_id]}
        return send(bob, room, content)

    def count(exact):
        return kit.name_of(activity_tile(app)) == f"Activity, {exact} unread notification{'' if exact == 1 else 's'}"

    def tab_mark(name, mark):
        node = tab(app, name)
        return node and node.get("description", "") == f"{name}, {mark}"

    def clear_single():
        node = t.wait("the group to offer Clear", lambda: next(
            (row for row in feed_rows(app) if rows_b4_b5.action_name(row, "Clear")), None), 12)
        app.ax("action", f"path={node['path']}", rows_b4_b5.action_name(node, "Clear"))

    bob.send_text(direct, "The first plain DM")
    bob.send_text(direct, "The second plain DM")
    dm_mention = "The DM also mentioning Alice"
    send(bob, direct, {"msgtype": "m.text", "body": dm_mention, "m.mentions": {"user_ids": [alice.user_id]}})
    reply("First followed reply")
    reply("Second followed reply")
    t.wait("two groups with five unread", lambda: len(feed_rows(app)) == 2 and count(5), 30)
    t.check(all(tab_mark(name, mark) for name, mark in [("All", "5 unread"), ("DMs", "3 unread"),
            ("Mentions", "1 unread"), ("Threads", "2 unread")]), "the four tab badges expose each exact count")
    capture(app, "activity-five-unread")
    press_tab(t, app, "Mentions")
    t.wait("only the overlapping mention", lambda: len(feed_rows(app)) == 1 and includes(app, [dm_mention]), 15)
    clear_single()
    t.wait("four unread after clearing just the mention", lambda: count(4) and not feed_rows(app), 20)
    press_tab(t, app, "DMs")
    t.wait("the remaining two plain DMs still grouped", lambda: len(feed_rows(app)) == 1 and "2 unread" in kit.name_of(feed_rows(app)[0]), 15)
    t.check(not includes(app, [dm_mention]), "clearing the mention preserves the two independent DMs")
    clear_single()
    t.wait("only the two thread replies count", lambda: count(2) and not feed_rows(app), 20)

    gear = t.wait("the Activity settings gear", lambda: kit.first_match(app.tree(30), role="AXButton", exact="Activity settings"), 15)
    title = "Count thread replies in the Activity badge"
    app.press(f"path={gear['path']}")
    app.press("role=AXMenuItem;exact=See all notification settings")
    app.wait_for("the gear opens Notifications for Accessibility", 15, role="AXCheckBox", label=title)
    rows_d7.close_settings(t, app)
    app.click(f"path={gear['path']}")
    app.press("role=AXMenuItem;exact=See all notification settings")
    checkbox = app.wait_for("the thread badge setting", 15, role="AXCheckBox", label=title)
    app.press(f"path={checkbox['path']}")
    rows_d7.close_settings(t, app)
    press_tab(t, app, "Threads")
    t.wait("the thread group stays unread behind the dot", lambda: len(feed_rows(app)) == 1 and "2 unread" in kit.name_of(feed_rows(app)[0])
           and kit.name_of(activity_tile(app)) == "Activity, unread messages", 20)
    t.check(tab_mark("All", "unread messages") and tab_mark("Threads", "unread messages"), "both matching tabs expose the dot")
    capture(app, "activity-unnumbered-thread-dot")
    send(bob, room, {"m.relates_to": {"rel_type": "m.annotation", "event_id": root, "key": "🎉"}}, "m.reaction")
    press_tab(t, app, "All")
    t.wait("a quiet reaction alongside the thread", lambda: len(feed_rows(app)) == 2 and includes(app, ["🎉"]), 20)
    t.check(kit.name_of(activity_tile(app)) == "Activity, unread messages", "a quiet reaction retains the dot")
    reply("A later personal mention in the thread", addressing=True)
    t.wait("the new personal mention still counts", lambda: count(1), 20)
    t.wait("the same new occurrence in All, Threads and Mentions", lambda: all(tab_mark(name, "1 unread")
           for name in ("All", "Threads", "Mentions")), 15)
    capture(app, "activity-numbered-thread-mention")


@kit.row("V969", "Activity follows future replies to a personal mention and honors an explicit unfollow", unlocked=True)
def activity_thread_follow(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Thread follow workshop", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Thread follow workshop")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    press_tab(t, app, "Threads")

    def mentions(body):
        return {"msgtype": "m.text", "body": body, "m.mentions": {"user_ids": [alice.user_id]}}

    root = send(bob, room, mentions("Root personally addressed to Alice"))
    other = bob.send_text(room, "Unrelated thread root")

    def reply(event, body, personal=False):
        content = mentions(body) if personal else {"msgtype": "m.text", "body": body}
        content["m.relates_to"] = {"rel_type": "m.thread", "event_id": event,
                                   "is_falling_back": True, "m.in_reply_to": {"event_id": event}}
        send(bob, room, content)

    reply(other, "Ordinary reply before participation")
    reply(root, "Followed reply to a personal root")
    reply(other, "Join this discussion, Alice", personal=True)
    t.wait("the root participation and reply mention form two Thread rows", lambda: len(feed_rows(app)) == 2 and
           includes(app, ["Followed reply to a personal root", "Join this discussion, Alice"]), 20)
    t.check(all("1 unread" in kit.name_of(node) for node in feed_rows(app)), "the ordinary reply before participation stays out")

    row_action(t, app, "Followed reply to a personal root", "More actions")
    unfollow = app.wait_for("the row's Unfollow Thread action", 15, role="AXMenuItem", exact="Turn off notifications for replies")
    capture(app, "activity-thread-unfollow-menu")
    app.press(f"path={unfollow['path']}")
    row_action(t, app, "Followed reply to a personal root", "More actions")
    app.wait_for("the explicit unfollow", 15, role="AXMenuItem", exact="Get notified about new replies")
    reply(root, "Ordinary reply after unfollow")
    reply(root, "A personal mention after unfollow", personal=True)
    press_tab(t, app, "Mentions")
    t.wait("personal mentions still qualify after unfollow", lambda: includes(app, ["A personal mention after unfollow"]), 20)
    press_tab(t, app, "Threads")
    t.wait("the original followed reply remains visible without the newer replies", lambda: len(feed_rows(app)) == 2 and
           includes(app, ["Followed reply to a personal root"]) and all("1 unread" in kit.name_of(n) for n in feed_rows(app)), 20)
    capture(app, "activity-thread-follow-state")
    subject = next(node for node in feed_rows(app) if "Followed reply to a personal root" in kit.name_of(node))
    app.press(f"path={subject['path']}")
    header = app.wait_for("the opened thread header's actions", 20, role="AXButton", exact="Thread Actions")
    app.press(f"path={header['path']}")
    follow = app.wait_for("the thread header offers the same follow choice", 15, role="AXMenuItem", exact="Get notified about new replies")
    capture(app, "activity-thread-follow-from-header")
    app.press(f"path={follow['path']}")
    header = app.wait_for("the thread header actions", 15, role="AXButton", exact="Thread Actions")
    app.press(f"path={header['path']}")
    app.wait_for("the thread header now follows replies", 15, role="AXMenuItem", exact="Turn off notifications for replies")
    reply(root, "An ordinary reply once following again")
    t.wait("the followed thread gains the new reply", lambda: includes(app, ["An ordinary reply once following again"]), 20)


@kit.row("V970", "Activity restores one cleared reply without consuming the new reply", unlocked=True)
def activity_restore_cleared_member(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Cleared thread workshop", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Cleared thread workshop")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    press_tab(t, app, "Threads")
    root = alice.send_text(room, "Proof of task delivery")

    def reply(body):
        return send(bob, room, {"msgtype": "m.text", "body": body, "m.relates_to": {"rel_type": "m.thread", "event_id": root,
                    "is_falling_back": True, "m.in_reply_to": {"event_id": root}}})

    def only_row(count):
        rows = feed_rows(app)
        return rows[0] if len(rows) == 1 and f"{count} notifications" in kit.name_of(rows[0]) else None

    def show_cleared():
        app.press("role=AXButton;label=Filters")
        cleared = app.wait_for("Cleared under Activity filters", 15, role="AXCheckBox", exact="Cleared items")
        app.press(f"path={cleared['path']}")
        app.in_app_step("keys", "role=AXCheckBox;exact=Cleared items", "dismiss the Activity filters", "escape")

    first = "The first cleared reply"
    second = "The second cleared reply"
    reply(first)
    reply(second)
    opening = t.wait("two grouped unread replies", lambda: only_row(2), 25)
    row_action(t, app, second if second in kit.name_of(opening) else first, "Clear")
    t.wait("the cleared group to leave the active feed", lambda: not feed_rows(app), 15)
    late = "A new reply after clear"
    reply(late)
    t.wait("the newly arrived reply stays unread", lambda: includes(app, [late]) and
           kit.name_of(activity_tile(app)) == "Activity, 1 unread notification", 20)

    show_cleared()
    archived = t.wait("two archived members in the same group", lambda: only_row(2), 20)
    row_action(t, app, second if second in kit.name_of(archived) else first, "More actions")
    restore = app.wait_for("the Restore menu for the cleared group", 15, role="AXMenuItem", exact="Restore")
    app.press(f"path={restore['path']}")
    member = app.wait_for("the first cleared member in Restore", 15, role="AXMenuItem", exact=first)
    capture(app, "activity-restore-individual-reply")
    app.press(f"path={member['path']}")
    t.wait("only the other cleared member stays in Cleared", lambda: len(feed_rows(app)) == 1 and
           includes(app, [second]) and not includes(app, [first]), 20)
    show_cleared()
    active = t.wait("one read restored reply and the new unread reply", lambda: only_row(2), 20)
    t.check("1 unread, 2 notifications" in kit.name_of(active), "restoring the first reply keeps the later arrival unread")
    capture(app, "activity-restored-and-unread-replies")


@kit.row("V971", "Activity distinguishes DMs and group DMs from small channels and preserves independent mentions", unlocked=True)
def activity_direct_and_group_sources(t):
    server = t.server()
    alice, bob, charlie = server.register("alice"), server.register("bob"), server.register("charlie")
    direct = bob.create_room("Activity direct", invite=[alice.user_id], direct=True)
    group = bob.create_room("Activity group direct", invite=[alice.user_id, charlie.user_id], direct=True)
    channel = bob.create_room("Activity two-person channel", invite=[alice.user_id])
    for room in (direct, group, channel):
        alice.join(room)
    charlie.join(group)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [direct, group]})
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    for name in ("Activity direct", "Activity group direct", "Activity two-person channel"):
        steps.wait_listed(t, app, name)
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    press_tab(t, app, "DMs")
    channel_text = "An ordinary post in a two-person channel"
    echo = "My own direct message from another device"
    direct_text = "A direct message from Bob"
    group_text = "A group direct message from Charlie"
    mention = "A personal mention sent inside a group DM"
    bob.send_text(channel, channel_text)
    alice.send_text(direct, echo)
    bob.send_text(direct, direct_text)
    charlie.send_text(group, group_text)
    t.wait("one-to-one and group DM rows", lambda: len(feed_rows(app)) == 2 and includes(app, [direct_text, group_text]), 25)
    send(bob, group, {"msgtype": "m.text", "body": mention, "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("three incoming occurrences across two groups", lambda: len(feed_rows(app)) == 2 and
           kit.name_of(activity_tile(app)) == "Activity, 3 unread notifications", 20)
    t.check(not includes(app, [channel_text]) and not includes(app, [echo]), "neither the small channel nor the own send adds a notification")
    capture(app, "activity-direct-and-group-sources")

    gear = t.wait("the Activity settings gear", lambda: kit.first_match(app.tree(30), role="AXButton", exact="Activity settings"), 15)
    app.click(f"path={gear['path']}")
    source = app.wait_for("the account's DM source switch", 15, role="AXCheckBox", exact="Direct and group messages")
    app.press(f"path={source['path']}")
    rows_d7.close_settings(t, app)
    t.wait("the independent mention to retain the only unread count", lambda: not feed_rows(app) and
           kit.name_of(activity_tile(app)) == "Activity, 1 unread notification", 20)
    press_tab(t, app, "Mentions")
    t.wait("the group DM mention remains eligible", lambda: len(feed_rows(app)) == 1 and includes(app, [mention]), 15)
    capture(app, "activity-mention-with-dms-off")


@kit.row("V972", "Activity respects receipt scope and a manual unread override", unlocked=True)
def activity_receipt_scope(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Receipt scopes in Activity", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Receipt scopes in Activity")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")

    def badge(count):
        if count == 1:
            return kit.name_of(activity_tile(app)) == "Activity, 1 unread notification"
        return kit.name_of(activity_tile(app)) == (f"Activity, {count} unread notifications" if count else "Activity")

    def receipt(user, event, scope=None):
        user.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(event)}",
                  {"thread_id": scope} if scope else {})

    def reply(root, body):
        return send(bob, room, {"msgtype": "m.text", "body": body, "m.relates_to": {"rel_type": "m.thread", "event_id": root,
                    "is_falling_back": True, "m.in_reply_to": {"event_id": root}}})

    first = alice.send_text(room, "The first root")
    second = alice.send_text(room, "The second root")
    mention = "A main-timeline mention"
    replies = ["A reply in the first thread", "A reply in the second thread"]
    send(bob, room, {"msgtype": "m.text", "body": mention, "m.mentions": {"user_ids": [alice.user_id]}})
    first_reply = reply(first, replies[0])
    reply(second, replies[1])
    end = bob.send_text(room, "A room post after both replies")
    t.wait("three unread Activity notifications", lambda: badge(3) and includes(app, [mention] + replies), 25)
    receipt(bob, end)
    t.check(badge(3), "another user's receipt is not an Activity acknowledgement")
    receipt(alice, end, "main")
    t.wait("the main-only receipt reads the main mention", lambda: badge(2), 20)
    receipt(alice, first_reply, first)
    t.wait("the thread receipt reads only the first thread", lambda: badge(1), 20)
    row_action(t, app, replies[0], "Mark as Unread")
    t.wait("the manual unread override adds the first thread again", lambda: badge(2), 20)
    receipt(alice, first_reply, first)
    capture(app, "activity-manual-unread-receipt-baseline")
    t.check(badge(2), "repeating the covering receipt does not remove the manual unread override")
    receipt(alice, end)
    t.wait("the newer unthreaded receipt covers both threads", lambda: badge(0), 20)
    t.check(len(feed_rows(app)) == 3 and all(", Read" in kit.name_of(node) for node in feed_rows(app)),
            "the three read notifications remain accessible in All")
    capture(app, "activity-after-unthreaded-receipt")


@kit.row("V973", "Activity keeps a saved view's unread badge while search refines the feed", unlocked=True)
def activity_saved_view_badge(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Release planning", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Release planning")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    press_tab(t, app, "Mentions")

    def mention(text):
        send(bob, room, {"msgtype": "m.text", "body": text, "m.mentions": {"user_ids": [alice.user_id]}})

    first = "Release checklist for Alice"
    second = "Testing notes for Alice"
    mention(first)
    mention(second)
    t.wait("both Mentions", lambda: len(feed_rows(app)) == 2 and includes(app, [first, second]), 20)
    app.press("id=activity-manage-views")
    create = app.wait_for("Create a custom view", 15, role="AXMenuItem", exact="Create a custom view")
    app.press(f"path={create['path']}")
    field = app.wait_for("the named view's field", 15, role="AXTextField", exact="View name")
    title = "Release mentions"
    app.set(f"path={field['path']}", title)
    save = app.wait_for("Save in the custom view editor", 15, role="AXButton", exact="Save")
    with fixture_database(t, "store.sqlite") as db:
        db.execute("CREATE TRIGGER refuse_fixture_view BEFORE INSERT ON activity_view BEGIN SELECT RAISE(ABORT,'fixture refusal'); END")
        db.commit()
        try:
            app.press(f"path={save['path']}")
            app.wait_for("the view write failure is identified", 15, role="AXStaticText", label="Couldn’t save this Activity view.")
            t.check(includes(app, [first, second]), "both notifications survive the failed save")
            capture(app, "activity-view-save-failed")
        finally:
            db.execute("DROP TRIGGER refuse_fixture_view")
    app.press("role=AXButton;exact=Try Again")

    def count(expected):
        view = tab(app, title)
        return view and view.get("description") == f"{title}, {expected} unread"

    t.wait("a new tab with the exact baseline count", lambda: count(2) and includes(app, [first, second]), 20)
    capture(app, "activity-saved-mentions")
    app.press("role=AXRadioButton;exact=Dense")
    t.wait("the saved view switches to single-line rows", lambda: all(r["frame"][3] <= 51 for r in feed_rows(app)), 12)
    app.press("role=AXButton;exact=Search activity")
    search = t.wait("the saved view's temporary search", lambda: local_search_field(app), 15)
    app.set(f"path={search['path']}", "checklist")
    t.wait("search keeps only the checklist", lambda: len(feed_rows(app)) == 1 and includes(app, [first]), 15)
    t.check(count(2), "temporarily narrowing the display preserves the saved baseline badge")
    mention("A new mention outside the temporary search")
    t.wait("the saved badge grows even while the new row is filtered out", lambda: count(3) and len(feed_rows(app)) == 1, 20)
    capture(app, "activity-saved-view-temporary-search")
    press_tab(t, app, "All")
    press_tab(t, app, title)
    t.wait("reopening the saved view reapplies its original predicate", lambda: count(3) and len(feed_rows(app)) == 3, 20)
    t.check(all(r["frame"][3] <= 51 for r in feed_rows(app)), "the saved view retains its Dense layout")
    capture(app, "activity-saved-dense")


@kit.row("V974", "Explicit Activity activation reads only after its source is visibly presented", unlocked=True)
def activity_activation_read(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Activity source review", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Activity source review")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    target = "The original reply under review"
    event = alice.send_text(room, target)
    emoji = "❤️"
    send(bob, room, {"m.relates_to": {"rel_type": "m.annotation", "event_id": event, "key": emoji}}, "m.reaction")

    quiet = t.wait("the quiet reaction in Activity", lambda: next(
        (node for node in feed_rows(app) if emoji in kit.name_of(node) and ", Read" in kit.name_of(node)), None), 20)
    t.check(not rows_b4_b5.action_name(quiet, "Mark as Unread"), "reactions cannot be marked unread")
    target = "Please review the revised copy"
    send(bob, room, {"msgtype": "m.text", "body": target, "m.mentions": {"user_ids": [alice.user_id]}})

    def mention(standing):
        return next((node for node in feed_rows(app) if target in kit.name_of(node) and standing in kit.name_of(node)), None)

    row_action(t, app, target, "Mark as Read")
    t.wait("the mention marked read", lambda: mention(", Read"), 15)
    row_action(t, app, target, "Mark as Unread")
    t.wait("the local unread flag on the mention", lambda: mention("1 unread"), 15)
    row_action(t, app, target, "Select notification")
    t.wait("the checked row to stay unread", lambda: mention("1 unread") and mention("Checked"), 10)
    capture(app, "activity-checked-unread")
    row_action(t, app, target, "Deselect notification")
    unread = t.wait("the mention still unread", lambda: mention("1 unread"), 10)
    app.press(f"role=AXButton;id={unread['identifier']}")
    t.wait("the actual mention in the opened transcript", lambda: rows_b4_b5.timeline_rows(app, target), 20)
    t.check(mention("1 unread") is not None, "opening behind another window preserves the unread flag")
    capture(app, "activity-source-in-unattended-window")

    app.set_attention("attended")
    t.wait("the explicitly opened source is read in the attended window", lambda: mention(", Read"), 20)
    capture(app, "activity-source-read-when-attended")


@kit.row("V975", "Activity represents canonical reactions quietly and replaces a removed addition", unlocked=True)
def activity_reaction_identity(t):
    server = t.server()
    alice, bob, charlie = server.register("alice"), server.register("bob"), server.register("charlie")
    room = bob.create_room("Activity reaction review", invite=[alice.user_id, charlie.user_id])
    alice.join(room)
    charlie.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Activity reaction review")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    own = alice.send_text(room, "My release note")
    another = charlie.send_text(room, "Someone else's note")

    def react(user, target, emoji):
        return send(user, room, {"m.relates_to": {"rel_type": "m.annotation", "event_id": target, "key": emoji}}, "m.reaction")

    def redact(user, event):
        user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/redact/{matrix.quote(event)}/{uuid.uuid4().hex}", {})

    def reactions(emoji):
        return [node for node in feed_rows(app) if emoji in kit.name_of(node)]

    party = "🎉"
    canonical = react(bob, own, party)
    try:
        duplicate = react(bob, own, party)
    except matrix.MatrixError as error:
        if error.status != 400 or json.loads(error.body).get("errcode") != "M_DUPLICATE_ANNOTATION":
            raise
        duplicate = None
        t.note("the server refuses a duplicate addition; the store fixture exercises concurrently valid duplicates")
    react(charlie, own, "👍")
    react(alice, own, "🔍")
    react(bob, another, "👎")
    message = "A numbered personal mention alongside reactions"
    send(bob, room, {"msgtype": "m.text", "body": message, "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("the independent mention and two quiet reactions", lambda: len(feed_rows(app)) == 3 and includes(app, [message, party, "👍"]), 25)
    original = reactions(party)[0]["identifier"]
    t.check(len(reactions(party)) == 1 and not reactions("🔍") and not reactions("👎"), "collapse duplicates and exclude self or another person's message")
    t.check(kit.name_of(activity_tile(app)) == "Activity, 1 unread notification", "the reactions do not raise the numbered badge")
    capture(app, "activity-canonical-reactions")
    if duplicate:
        redact(bob, duplicate)
        t.check(len(reactions(party)) == 1, "removing the duplicate leaves the original reaction")
    redact(bob, canonical)
    t.wait("the last valid party reaction withdrawn", lambda: not reactions(party), 20)
    react(bob, own, party)
    t.wait("a genuinely new party reaction with a new identity", lambda: len(reactions(party)) == 1 and
           reactions(party)[0]["identifier"] != original, 20)
    t.check(kit.name_of(activity_tile(app)) == "Activity, 1 unread notification", "a re-added reaction remains quiet")
    capture(app, "activity-readded-reaction")


@kit.row("V976", "Activity remembers invitation outcomes by transition and withdraws revoked invitations", unlocked=True)
def activity_invitation_history(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    bob.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(bob.user_id)}/displayname", {"displayname": "Bob"})
    room = bob.create_room("Release planning")
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")

    def invitation(count=1):
        rows = feed_rows(app)
        return rows[0] if len(rows) == count and "Invitation to" in kit.name_of(rows[0]) else None

    bob.invite(room, alice.user_id)
    original = t.wait("one unread invitation", lambda: invitation() and kit.name_of(activity_tile(app)) ==
                      "Activity, 1 unread notification" and invitation(), 20)
    capture(app, "activity-pending-invitation")
    app.press("role=AXRadioButton;exact=Dense")
    t.wait("the same invitation in Dense", invitation, 10)
    capture(app, "activity-pending-invitation-dense")
    app.press("role=AXRadioButton;exact=Detailed")
    bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/kick", {"user_id": alice.user_id})
    t.wait("the withdrawn invite and its badge to disappear", lambda: not feed_rows(app) and kit.name_of(activity_tile(app)) == "Activity", 20)
    bob.invite(room, alice.user_id)
    newest = t.wait("a real reinvite has a new occurrence", lambda: invitation() and invitation()["identifier"] != original["identifier"]
                    and invitation(), 20)
    app.press(f"path={newest['path']}")
    t.wait("the enabled Accept button in the opened invitation", lambda: next((n for n in app.tree(30)
                    if n["role"] == "AXButton" and kit.named(n, "Accept") and n.get("enabled")), None), 20)
    app.press("role=AXButton;exact=Accept")
    steps.wait_open(t, app, "Release planning", 25)
    t.wait("the same invitation to become Joined and read", lambda: invitation() and "Joined" in kit.name_of(invitation()) and
           invitation()["identifier"] == newest["identifier"] and kit.name_of(activity_tile(app)) == "Activity", 20)
    capture(app, "activity-joined-invitation")

    later = bob.create_room("Optional invitation")
    bob.invite(later, alice.user_id)
    decline = t.wait("the second room's pending invite", lambda: next((n for n in feed_rows(app)
                     if "Optional invitation" in kit.name_of(n) and "1 unread" in kit.name_of(n)), None), 20)
    app.press(f"path={decline['path']}")
    t.wait("the enabled Decline button in the opened invitation", lambda: next((n for n in app.tree(30)
                    if n["role"] == "AXButton" and kit.named(n, "Decline") and n.get("enabled")), None), 20)
    app.press("role=AXButton;exact=Decline")
    def neutral_decline():
        return next((n for n in feed_rows(app) if "declined" in kit.name_of(n).casefold() and "Optional invitation" not in kit.name_of(n)), None)

    declined = t.wait("the declined invitation remains as a neutral read history row", lambda: neutral_decline() and
                      kit.name_of(activity_tile(app)) == "Activity" and neutral_decline(), 25)
    t.check("Detail open" not in kit.name_of(declined), "the now-unavailable source is closed")
    t.check(declined["frame"][1] >= viewport_of(app, declined)["frame"][1] - 1,
            "the newest neutral invitation is visible at the top of an unscrolled feed")
    capture(app, "activity-declined-invitation")

    private = "Private work after the invitation"
    send(bob, room, {"msgtype": "m.text", "body": private, "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("the joined membership has a real mention", lambda: includes(app, [private]), 20)
    bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/kick", {"user_id": alice.user_id})
    t.wait("the revoked room loses its mention and invitation metadata", lambda: len(feed_rows(app)) == 2 and
           not includes(app, [private]) and not includes(app, ["Release planning"]) and kit.name_of(activity_tile(app)) == "Activity", 20)
    capture(app, "activity-invitation-after-revocation")


@kit.row("V977", "Activity shares triage within an account and closes detached windows on sign-out", unlocked=True)
def activity_detached_account_boundary(t):
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    alice_room = carol.create_room("Alice's activity room", invite=[alice.user_id])
    bob_room = carol.create_room("Bob's activity room", invite=[bob.user_id])
    alice.join(alice_room)
    bob.join(bob_room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Alice's activity room")

    def notify(room, user, text):
        return send(carol, room, {"msgtype": "m.text", "body": text, "m.mentions": {"user_ids": [user.user_id]}})

    def scoped_window(detached):
        return next((node for node in app.tree(30) if node["role"] == "AXWindow"
                     and (node.get("title", "").startswith("Activity · ") if detached else node.get("title", "") == "Activity")), None)

    def rows_in(detached):
        window = scoped_window(detached)
        return [node for node in feed_rows(app) if window and node["path"].startswith(window["path"] + "/")]

    def shows_only(detached, text):
        rows = rows_in(detached)
        return len(rows) == 1 and text in kit.name_of(rows[0])

    first = "Visible to Alice alone"
    rail = t.wait("Alice's Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    notify(alice_room, alice, first)
    t.wait("the original mention in Alice's Activity", lambda: includes(app, [first]), 20)
    app.press("id=activity-manage-views")
    detach = app.wait_for("Open Activity in New Window", 15, role="AXMenuItem", exact="Open Activity in New Window")
    app.press(f"path={detach['path']}")
    original = t.wait("Alice's original mention in both windows", lambda: rows_in(False) and rows_in(True) and
                      rows_in(False)[0]["identifier"] == rows_in(True)[0]["identifier"] and rows_in(False)[0], 20)
    t.check(alice.user_id in scoped_window(True)["title"], "the detached window identifies its owning account")
    _, _, width, height = scoped_window(True)["frame"]
    t.check(abs(width - 860) <= 1 and height >= 620, "the detached inbox opens at its intended default size")
    capture(app, "activity-alice-detached-appearance", window_of="role=AXWindow;label=Activity ·")
    app.ax("action", f"path={original['path']}", rows_b4_b5.action_name(original, "Clear"))
    t.wait("clearing one account's occurrence updates its two windows", lambda: not rows_in(False) and not rows_in(True), 20)

    rows_a6.account_menu(t, app, alice, "Add Account…")
    steps.sign_in(t, app, server, bob)
    steps.wait_listed(t, app, "Bob's activity room")
    bob_rail = t.wait("Bob's Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={bob_rail['path']}")
    alice_text, bob_text = "Only Alice sees the follow-up", "A separate Activity inbox for Bob"
    notify(alice_room, alice, alice_text)
    notify(bob_room, bob, bob_text)
    t.wait("both accounts to display only their own notification", lambda: shows_only(False, bob_text) and shows_only(True, alice_text), 20)
    capture(app, "activity-bob-main-window")

    rows_a6.remove_account(t, app, alice)
    t.wait("Alice's detached Activity closes at departure", lambda: not scoped_window(True), 30)
    rows_d7.close_settings(t, app)
    notify(alice_room, alice, "An arrival after Alice signed out")
    t.check(not scoped_window(True), "a signed-out account's detached window cannot return")
    bob_rail = t.wait("Bob's rail after Alice signs out", lambda: activity_tile(app), 15)
    app.press(f"path={bob_rail['path']}")
    t.wait("Bob's Activity remains separate after Alice leaves", lambda: includes(app, [bob_text]) and not includes(app, [alice_text]), 20)


@kit.row("V978", "Activity follows new arrivals at the top and keeps the visible anchor after scrolling", unlocked=True)
def activity_feed_scroll_anchor(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Activity scroll anchor", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Activity scroll anchor")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")

    def mention(text):
        send(bob, room, {"msgtype": "m.text", "body": text, "m.mentions": {"user_ids": [alice.user_id]}})

    def shows(text):
        return next((node for node in feed_rows(app) if text in kit.name_of(node)), None)

    for index in range(18):
        mention(f"A scrollable mention {index:02d}")
    t.wait("all initial rows", lambda: len(feed_rows(app)) == 18, 25)
    at_top = "The latest arrival at the top"
    mention(at_top)
    newest = t.wait("the new first row", lambda: shows(at_top), 15)
    viewport = viewport_of(app, newest)
    top = viewport["frame"][1]
    t.check(abs(newest["frame"][1] - top) <= 1, "arriving at the top keeps the new first row at the viewport's top")
    capture(app, "activity-anchored-at-top")

    app.scroll(f"path={viewport['path']}", by=335)
    t.wait("the viewport to move past the newest item", lambda: shows(at_top)["frame"][1] < top - 100, 15)
    anchor = next(node for node in feed_rows(app) if node["frame"][1] >= top)
    offset = anchor["frame"][1]
    in_background = "The latest arrival while reading older rows"
    mention(in_background)
    t.wait("the new arrival enters the feed while scrolled", lambda: shows(in_background), 15)
    restored = next(node for node in feed_rows(app) if node["identifier"] == anchor["identifier"])
    t.check(abs(restored["frame"][1] - offset) <= 1, "a scrolled reader retains the same row at the same offset")
    t.check(shows(in_background)["frame"][1] < top, "the introduction of a newer row does not jump the scrolled feed")
    capture(app, "activity-anchored-while-scrolled")


@kit.row("V979", "Activity's mention facets refine the matching occurrences without changing the baseline badges", unlocked=True)
def activity_mention_facets(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Activity filters", invite=[alice.user_id])
    alice.join(room)
    app = launch(t, env={"FABRIC_SUITE_DELAY_ACTIVITY_FILTERS": "1"})
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Activity filters")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    personal, broadcast = "A personal message for Alice", "A reminder for the whole room"
    send(bob, room, {"msgtype": "m.text", "body": personal, "m.mentions": {"user_ids": [alice.user_id]}})
    send(bob, room, {"msgtype": "m.text", "body": broadcast, "m.mentions": {"room": True}})
    t.wait("the two kinds of mention", lambda: len(feed_rows(app)) == 2 and includes(app, [personal, broadcast]), 20)
    press_tab(t, app, "Mentions")
    t.wait("the unrefined Mentions preset", lambda: len(feed_rows(app)) == 2 and includes(app, [personal, broadcast]), 15)
    preset = {node["identifier"] for node in feed_rows(app)}
    press_tab(t, app, "All")
    app.press("role=AXButton;exact=Filters")
    try:
        expand = t.wait("Expand Mentions in Filters", lambda: kit.first_match(app.tree(30), role="AXDisclosureTriangle", exact="Expand Mentions"), 15)
    except kit.Fail:
        capture(app, "activity-filter-disclosure-unavailable")
        raise
    app.click("role=AXButton;exact=Filters")
    t.wait("clicking the open filter button dismisses its panel", lambda: not app.find(role="AXCheckBox", exact="Threads"), 8)
    app.click("role=AXButton;exact=Filters")
    expand = app.wait_for("the filter button reopens the checklist", 10, role="AXDisclosureTriangle", exact="Expand Mentions")
    capture(app, "activity-filter-open", window_of="role=AXCheckBox;exact=Threads")
    app.click(f"path={expand['path']}")
    you = app.wait_for("the personal mentions facet", 15, role="AXCheckBox", exact="You")
    window = next(n for n in app.tree(30) if n["role"] == "AXWindow" and n.get("title") == "Activity")
    def feed_pixels(phase):
        name = "activity-filter-frame-" + phase
        shot = app.in_app_picture(name, name, window_of="role=AXTable;exact=Activity notifications")
        picture = Picture(Path(shot["path"]), window["frame"])
        return [picture.region(relative(row["frame"], window["frame"]), step=3) for row in feed_rows(app)]
    before = feed_pixels("before")
    app.click(f"path={you['path']}")
    t.check({row["identifier"] for row in feed_rows(app)} == preset, "both old rows stay painted while the filter read is held")
    t.check(tab(app, "Mentions")["description"] == "Mentions, 2 unread", "badge stays painted during the read")
    t.check(not local_search_field(app) and not app.find(role="AXTextField", exact="Find a conversation or section"),
            "the click kept the filter checklist open without starting a search")
    for index in range(3):
        t.check(feed_pixels(str(index)) == before, "the painted rows stay pixel-stable while the replacement read is held")
    capture(app, "activity-filter-pending")
    t.wait("the You facet matches only the personal mention", lambda: len(feed_rows(app)) == 1 and includes(app, [personal]), 15)
    parent = app.wait_for("the Mentions parent is mixed", 15, role="AXCheckBox", exact="Mentions")
    t.check(str(parent["value"]).casefold() in ("2", "mixed"), "the parent Accessibility state names the partial selection")
    t.check(tab(app, "Mentions")["description"] == "Mentions, 2 unread", "refining All keeps the saved Mentions badge")
    capture(app, "activity-filter-expanded-mixed")
    capture(app, "activity-filter-mixed-popover", window_of="role=AXCheckBox;exact=Everyone")
    app.click(f"path={parent['path']}", at=(20, parent["frame"][3] / 2))
    t.wait("the parent selects every mention type", lambda: {row["identifier"] for row in feed_rows(app)} == preset, 15)
    capture(app, "activity-all-with-mentions-filter")
    app.click("role=AXDisclosureTriangle;exact=Collapse Mentions")
    for title in ("DMs", "Threads", 'Channels set to "all new posts"', "Reactions", "Invitations", "Apps", "Reminders", "VIP", "Cleared items"):
        selector = "role=AXCheckBox;exact=" + title
        cell = app.wait_for(title + " in the filter menu", 8, role="AXCheckBox", exact=title)
        app.click(selector, at=(cell["frame"][2] - 8, cell["frame"][3] / 2))
        t.check(str(app.find(role="AXCheckBox", exact=title)["value"]) == "1", title + " toggled through the empty side of its row")
        app.click(selector, at=(75, cell["frame"][3] / 2))
        t.check(str(app.find(role="AXCheckBox", exact=title)["value"]) == "0", title + " toggled back through its label")
    t.wait("the last predicate wins after rapid clicks", lambda: {r["identifier"] for r in feed_rows(app)} == preset, 10)
    notice = "Automated build finished"
    send(bob, room, {"msgtype": "m.notice", "body": notice, "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("an automated mention joins the two personal messages", lambda: len(feed_rows(app)) == 3, 15)
    source = app.wait_for("Notifications from", 10, role="AXPopUpButton", label="Notifications from")
    for choice, expected in (("Apps and agents", 1), ("People", 2)):
        app.in_app_menu(f"path={source['path']}", choice, "choose the Activity notification source")
        t.wait("the source choice filters the feed", lambda: len(feed_rows(app)) == expected and includes(app, [notice] if expected == 1 else [personal, broadcast]), 12)
    t.check(not local_search_field(app) and not app.find(role="AXList", exact="Search suggestions")
            and not app.find(role="AXTextField", exact="Find a conversation or section"), "both workspace and Activity search stayed closed")
    capture(app, "activity-filter-checked", window_of="role=AXCheckBox;exact=Mentions")
    app.click("role=AXButton;exact=Create Custom View")
    app.wait_for("name the filtered custom view", 10, role="AXTextField", label="View name")



@kit.row("V980", "Activity intersects notification types with searchable conversation, section, tag and space scopes", unlocked=True)
def activity_scope_filters(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    blue = bob.create_room("Blue Horizon", invite=[alice.user_id])
    red = bob.create_room("Red Lantern", invite=[alice.user_id])
    space = bob.call("POST", "/_matrix/client/v3/createRoom", {"name": "Operations space", "preset": "private_chat",
                     "invite": [alice.user_id], "creation_content": {"type": "m.space"}})["room_id"]
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(space)}/state/m.space.child/{matrix.quote(red)}", {"via": ["localhost"]})
    for room in (space, blue, red):
        alice.join(room)

    def tag_path(name):
        return f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/rooms/{matrix.quote(red)}/tags/{matrix.quote(name)}"

    alice.call("PUT", tag_path("m.favourite"), {})
    alice.call("PUT", tag_path("u.operations"), {})
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    for name in ("Blue Horizon", "Red Lantern"):
        steps.wait_listed(t, app, name)
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    blue_text, red_text = "Work in the Blue Horizon room", "Work in the Red Lantern room"
    for room, text in ((blue, blue_text), (red, red_text)):
        send(bob, room, {"msgtype": "m.text", "body": text, "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("the two independent mentions", lambda: len(feed_rows(app)) == 2 and includes(app, [blue_text, red_text]), 20)
    press_tab(t, app, "Mentions")
    app.press("role=AXButton;exact=Filters")
    button = app.wait_for("the scope chooser button", 15, role="AXButton", exact="Specific channel or section")
    app.press(f"path={button['path']}")
    search = "role=AXTextField;exact=Find a conversation or section"

    def choose(term, label):
        app.wait_for("the scope picker search field", 10, role="AXTextField", exact="Find a conversation or section")
        app.in_app_step("set", search, f"edit the Activity scope search to {term}", term)
        try:
            option = app.wait_for(f"the {label} scope", 15, role="AXCheckBox", exact=label)
        except kit.Fail:
            capture(app, "activity-scope-missing", window_of=search)
            raise
        app.press(f"path={option['path']}")

    def shows_only(text):
        return len(feed_rows(app)) == 1 and includes(app, [text])

    app.in_app_step("set", search, "misspell a room name", "Bloo Horizon")
    app.wait_for("why the search was empty", 12, role="AXStaticText", label="No matching conversations")
    capture(app, "activity-no-matching-scopes", window_of=search)
    app.in_app_step("set", search, "clear the scope search", "")
    app.wait_for("the scope list returned after clearing", 12, role="AXCheckBox", exact="Blue Horizon")
    capture(app, "activity-restored-scopes", window_of=search)
    choice = app.wait_for("a visible scope to click", 10, role="AXCheckBox", exact="Blue Horizon")
    panel = next(n for n in app.tree(30) if n["role"] == "AXWindow" and choice["path"].startswith(n["path"] + "/"))
    t.check(choice["frame"][2] > 80 and inside(choice["frame"], panel["frame"]), "the scope rows are painted inside the panel")
    choose("Blue", "Blue Horizon")
    t.wait("the room scope matches only the Blue mention", lambda: shows_only(blue_text), 15)
    capture(app, "activity-room-scope-picker", window_of=search)
    choose("Favourites", "Favourites")
    t.wait("the scopes are alternatives", lambda: len(feed_rows(app)) == 2 and includes(app, [blue_text, red_text]), 15)
    alice.call("DELETE", tag_path("m.favourite"))
    t.wait("the saved section follows current membership", lambda: shows_only(blue_text), 20)
    choose("operations", "operations")
    t.wait("the user tag scope finds the Red mention", lambda: len(feed_rows(app)) == 2 and includes(app, [red_text]), 15)
    choose("operations", "operations")
    choose("space", "Operations space")
    t.wait("the space scope includes its accessible descendant", lambda: len(feed_rows(app)) == 2 and includes(app, [red_text]), 15)
    t.check(kit.name_of(activity_tile(app)) == "Activity, 2 unread notifications", "scope changes leave account attention alone")
    capture(app, "activity-space-scope-picker", window_of=search)
    app.press("role=AXButton;exact=Back to filters")
    app.in_app_step("keys", "role=AXButton;exact=Specific channel or section", "dismiss the Activity filters", "escape")
    t.wait("Escape closed the checklist after returning from its search editor", lambda: not app.find(role="AXCheckBox", exact="VIP"), 8)
    capture(app, "activity-scoped-mentions")
    cara = server.register("cara")
    bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(blue)}/invite", {"user_id": cara.user_id})
    cara.join(blue)
    dm = bob.create_room("Direct with Bob", invite=[alice.user_id], direct=True)
    alice.join(dm)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [dm]})
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/rooms/{matrix.quote(dm)}/tags/m.favourite", {})
    send(cara, blue, {"msgtype": "m.text", "body": "A mention from Cara", "m.mentions": {"user_ids": [alice.user_id]}})
    press_tab(t, app, "All")
    t.wait("both senders before the VIP filter", lambda: includes(app, [blue_text, red_text, "A mention from Cara"]), 15)
    app.press("role=AXButton;exact=Filters")
    app.wait_for("the reopened filter menu", 8, role="AXCheckBox", exact="VIP")
    app.click("role=AXCheckBox;exact=VIP")
    t.wait("VIP keeps the favourite person's mentions across rooms", lambda: len(feed_rows(app)) == 2 and includes(app, [blue_text, red_text]), 15)


@kit.row("V981", "Activity states when older Mentions coverage is incomplete and imports only justified history", unlocked=True)
def activity_older_mentions(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Activity history", invite=[alice.user_id])
    alice.join(room)
    text = "A mention before this device signed in"
    event = send(bob, room, {"msgtype": "m.text", "body": text, "m.mentions": {"user_ids": [alice.user_id]}})
    for number in range(65):
        send(bob, room, {"msgtype": "m.text", "body": f"Ordinary history {number}"})
    provided = None
    try:
        provided = alice.call("GET", "/_matrix/client/v3/notifications?only=highlight&limit=20").get("notifications", [])
    except matrix.MatrixError as error:
        if error.status != 404 and "M_UNRECOGNIZED" not in error.body:
            raise
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Activity history")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    press_tab(t, app, "Mentions")
    load = app.wait_for("an action to complete the available history", 15, role="AXButton", exact="Load older mentions")
    t.wait("an honest incomplete history notice", lambda: any("Older mentions on the server" in value for value in app.texts()), 15)
    capture(app, "activity-mentions-incomplete-history")
    app.press(f"path={load['path']}")
    if provided is None:
        t.wait("the unavailable server history notice", lambda: any("server doesn’t provide older mentions" in value for value in app.texts()), 15)
    elif any(item.get("event", {}).get("event_id") == event for item in provided):
        t.wait("the archived mention is included", lambda: includes(app, [text]), 20)
    else:
        t.wait("the server finished listing its older mentions", lambda: not app.find(role="AXButton", exact="Load older mentions", quick=True), 20)
        t.check(not includes(app, [text]), "a server response with no record for the older mention produces no invented item")
    t.check(kit.name_of(activity_tile(app)) == "Activity", "history does not fabricate attention")
    capture(app, "activity-mentions-history-answer")


@kit.row("V982", "Activity replies use the thread composer, lose their replied mark on refusal and regain it on retry", unlocked=True)
def activity_reply_delivery(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Activity replies", invite=[alice.user_id])
    alice.join(room)
    proxy = rows_a17.RefusingProxy(t, server.port, t.instance.port_base + 7)
    app = launch(t)
    steps.sign_in(t, app, proxy.url, alice)
    steps.wait_listed(t, app, "Activity replies")
    app.resize(1280, 800)
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    source = "Can you confirm the Activity release?"
    reply = "Yes, the reply is ready."
    root = send(bob, room, {"msgtype": "m.text", "body": source, "m.mentions": {"user_ids": [alice.user_id]}})
    row_action(t, app, source, "More actions")
    app.press("role=AXMenuItem;exact=Reply in Thread")
    field = app.wait_for("the thread's normal message composer", 20, role="AXTextArea", label="Reply")
    app.set(f"path={field['path']}", reply)
    capture(app, "activity-reply-thread-draft")
    proxy.refusing = True
    app.in_app_step("keys", f"path={field['path']}", "send through the thread composer", "return")
    def reply_cell():
        return app.find(role="AXCell", label=reply)

    cell = t.wait("normal refused reply offers Try Again", lambda: (node if rows_a17.custom_action(node, "Try Again") else None)
                  if (node := reply_cell()) else None, 20)
    t.wait("the failed response has no Replied status", lambda: not any(
        source in kit.name_of(node) and "Replied" in kit.name_of(node) for node in feed_rows(app)), 15)
    capture(app, "activity-reply-refused")

    proxy.refusing = False
    kit.act_on_message(app, "retry the refused Activity reply", reply_cell,
                       lambda query, node: app.ax("action", query, rows_a17.custom_action(node, "Try Again")),
                       last_seen=cell["path"])
    t.wait("the Activity row shows Replied after acceptance", lambda: any(
        source in kit.name_of(node) and "Replied" in kit.name_of(node) for node in feed_rows(app)), 20)
    messages = bob.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?dir=b&limit=20")["chunk"]
    matched = [event for event in messages if event.get("content", {}).get("body", "").endswith(reply)]
    t.check(len(matched) == 1 and matched[0]["sender"] == alice.user_id, "the original transaction reaches the room once")
    relation = matched[0]["content"].get("m.relates_to", {})
    t.check(relation.get("rel_type") == "m.thread" and relation.get("event_id") == root, "the reply stays in the source thread")

    def check_split(name, minimum_height):
        capture(app, name)
        visible = next(node for node in feed_rows(app) if source in kit.name_of(node))
        viewport = viewport_of(app, visible)
        t.check(abs(visible["frame"][2] - viewport["frame"][2]) <= 2, "the Activity card fills its resized feed")
        t.check(visible["frame"][3] >= minimum_height, "the card leaves room for its preview and reply status")

    check_split("activity-reply-delivered", 65)
    app.resize(940, 640)
    check_split("activity-reply-narrow-split", 92)
    app.resize(472, 480)
    t.check(app.find(role="AXTextArea", label="Reply") is not None, "the thread composer remains reachable at minimum width")
    t.check(not feed_rows(app), "the narrow detail shows one pane")
    capture(app, "activity-reply-minimum")


@kit.row("V983", "Activity fills its window and loads the next page by scrolling", unlocked=True)
def activity_scroll_pagination(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Activity pagination", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Activity pagination")
    app.resize(1280, 800)
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")

    def mention(text):
        send(bob, room, {"msgtype": "m.text", "body": text, "m.mentions": {"user_ids": [alice.user_id]}})

    def named(text):
        return next((node for node in feed_rows(app) if text in kit.name_of(node)), None)

    for index in range(61):
        mention(f"Pagination message {index:02d}. Can you take a look at the numbers before the review?")
    newest = t.wait("the newest mention", lambda: named("Pagination message 60"), 30)
    viewport = viewport_of(app, newest)
    t.check(newest["frame"][2] >= 1100, "the wide feed has the full workspace width")
    t.check(not app.find(role="AXButton", exact="Load more", quick=True), "no pagination button appears")
    t.check(not named("Pagination message 00"), "the oldest notification is outside the first page")
    capture(app, "activity-wide-detailed")

    app.scroll(f"path={viewport['path']}", by=1600, times=5)
    t.wait("the second page follows the first without a button press", lambda: named("Pagination message 00"), 20)
    before = next(node for node in feed_rows(app) if node["frame"][1] >= viewport["frame"][1])
    mention("A new notification while reading the second page")
    t.wait("the live notification enters the first page", lambda: named("A new notification while reading the second page"), 20)
    after = next(node for node in feed_rows(app) if node["identifier"] == before["identifier"])
    t.check(abs(before["frame"][1] - after["frame"][1]) <= 1, "the loaded page keeps its visible position during sync")
    capture(app, "activity-next-page")


@kit.row("V984", "Search results and the coverage note use the full width of a wide workspace", unlocked=True)
def search_wide_workspace(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Workspace search", invite=[alice.user_id])
    alice.join(room)
    for index in range(90):
        bob.send_text(room, f"Previous dispatch {index}")
    query = "harborledger"
    bob.send_text(room, f"The {query} summary is ready. The dispatch and receipts are in the second section.")
    app = launch(t)
    rows_h.ready(t, app, server, alice)
    app.resize(1280, 800)
    rows_h.open_results(t, app, query)
    rows_h.hits(t, app, query, 30)
    tree = app.tree(30)
    page = rows_h.results_page(tree)
    results = rows_h.result_rows(tree, page)
    left, _, width, _ = page["frame"]
    t.check(results[0]["frame"][2] >= width - 34, "the result card reaches both workspace margins")
    coverage = next((node for node in rows_h.under(tree, page, "AXStaticText")
                     if "Searched back" in kit.name_of(node) or "still downloading" in kit.name_of(node)), None)
    t.check(coverage is not None, "the search shows incomplete-history coverage")
    t.check(coverage["frame"][0] >= left and coverage["frame"][2] >= width - 54, "the coverage text uses the same wide column")
    capture(app, "search-wide-results-and-coverage")


@kit.row("V985", "Long channel names keep their beginnings in the sidebar", unlocked=True)
def sidebar_long_names(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    names = ("Contracts Team Retreat in June with the Platform, Research and Support teams",
             "Culture: Parity Forum Notifications and Community Office Hours",
             "Help Desk: Developer Relations and Documentation",
             "الإعلانات الرئيسية لفريق الإصدارات والتحديثات الأسبوعية")
    for name in names:
        room = bob.create_room(name, invite=[alice.user_id])
        alice.join(room)
        bob.send_text(room, "A separate message preview should never appear in the channel name tooltip.")
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    for name in names:
        steps.wait_listed(t, app, name)
    capture(app, "sidebar-tail-truncation")


@kit.row("V986", "Clicking the text of an Activity card opens its source in both densities", unlocked=True)
def activity_card_text_click(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    rooms = {}
    for density in ("Detailed", "Dense"):
        room = bob.create_room(f"{density} review", invite=[alice.user_id])
        alice.join(room)
        rooms[density] = room
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    for density in rooms:
        steps.wait_listed(t, app, f"{density} review")
    app.resize(1280, 800)
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")

    for density, room in rooms.items():
        app.press(f"role=AXRadioButton;exact={density}")
        body = f"Please review the {density.lower()} notification"
        send(bob, room, {"msgtype": "m.text", "body": body, "m.mentions": {"user_ids": [alice.user_id]}})
        row = t.wait(f"the {density} notification", lambda: next(
            (node for node in feed_rows(app) if body in kit.name_of(node)), None), 20)
        # Click the excerpt in both layouts. The sender opens a separate profile.
        point = (105, 55) if density == "Detailed" else (236, 24)
        query = f"role=AXButton;id={row['identifier']}"
        capture(app, f"activity-{density.lower()}-before-text-click")
        # Command delivers the mouse click to this background test window without taking desktop focus.
        app.click(query, at=point, modifiers=("command",))
        t.wait(f"the {density} text click to open its own conversation",
               lambda: rows_b4_b5.timeline_rows(app, body), 12)
        capture(app, f"activity-{density.lower()}-after-text-click")


@kit.row("V987", "Activity details close back to the feed and leave global search in place", unlocked=True)
def activity_close_detail(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    direct = bob.create_room("Review DM", invite=[alice.user_id], direct=True)
    channel = bob.create_room("Review channel", invite=[alice.user_id])
    for room in (direct, channel):
        alice.join(room)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [direct]})

    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Review DM")
    steps.wait_listed(t, app, "Review channel")
    app.resize(1280, 800)
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    dm = "A direct message to review"
    mention = "A channel mention to review"
    thread = "A thread reply to review"
    bob.send_text(direct, dm)
    original = alice.send_text(direct, "The message with a reaction")
    send(bob, direct, {"m.relates_to": {"rel_type": "m.annotation", "event_id": original, "key": "🎉"}}, "m.reaction")
    root = alice.send_text(channel, "Thread root")
    send(bob, channel, {"msgtype": "m.text", "body": thread, "m.relates_to": {
        "rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root},
    }})
    send(bob, channel, {"msgtype": "m.text", "body": mention, "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("all four sources in Activity", lambda: includes(app, [dm, mention, thread, "🎉"]), 25)

    def search_frame():
        return app.find(role="AXTextField", label="fabric.toolbar.search")["frame"]

    for width, height in ((1280, 800), (472, 480)):
        app.resize(width, height)
        resting = search_frame()
        for kind, text, close_name in (("dm", dm, "Close Conversation"), ("reaction", "🎉", "Close Conversation"),
                                       ("mention", mention, "Close Conversation"), ("thread", thread, "Close Thread")):
            row = t.wait(f"{kind} in the feed", lambda: next(
                (node for node in feed_rows(app) if text in kit.name_of(node)), None), 12)
            app.press(f"role=AXButton;id={row['identifier']}")
            close = app.wait_for(f"{close_name} on the {kind} detail", 12, role="AXButton", exact=close_name)
            source = "The message with a reaction" if kind == "reaction" else text
            t.wait(f"the {kind} source message in the transcript", lambda: rows_b4_b5.timeline_rows(app, source), 20)
            t.check(search_frame() == resting, f"opening {kind} at {width} pt keeps the search field at {resting}")
            window = app.find(role="AXWindow")["frame"]
            shot = Picture(capture(app, f"activity-{kind}-detail-{width}", measure=True), window)
            x, y, w, h = relative(close["frame"], window)
            glyph = (x + w / 2 - 8, y + h / 2 - 8, 16, 16)
            t.check(shot.ink_area(glyph, shot.background(glyph)) > 8, f"a visible × is drawn in the {kind} close button")
            app.click(f"role=AXButton;exact={close_name}", modifiers=("command",))
            t.wait("the same row back in the feed with its detail closed", lambda: any(
                node["identifier"] == row["identifier"] and "Detail open" not in kit.name_of(node)
                for node in feed_rows(app)) and not app.find(role="AXButton", exact=close_name, quick=True), 15)
            t.check(search_frame() == resting, "closing the detail keeps the search field in place")
        capture(app, f"activity-closed-{width}")

    app.resize(1280, 800)
    for text, close_name in ((thread, "Close Thread"), (mention, "Close Conversation"), (dm, "Close Conversation")):
        row = t.wait(f"{text} while navigating beside the feed", lambda: next(
            (node for node in feed_rows(app) if text in kit.name_of(node)), None), 12)
        app.press(f"role=AXButton;id={row['identifier']}")
        app.wait_for(f"the close control for {text}", 12, role="AXButton", exact=close_name)
        t.wait(f"{text} in the open source", lambda: rows_b4_b5.timeline_rows(app, text), 20)
        if close_name == "Close Conversation":
            t.check(not app.find(role="AXButton", exact="Close Thread", quick=True), "the previous thread has left the detail")


@kit.row("V988", "The sidebar keeps its pointing hand over a selected channel and the next channel", unlocked=True)
def sidebar_channel_cursor(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    names = ("Cursor one", "Cursor two")
    for name in names:
        room = bob.create_room(name, invite=[alice.user_id])
        alice.join(room)
        bob.send_text(room, f"Welcome to {name}")
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    for name in names:
        steps.wait_listed(t, app, name)
    app.resize(1280, 800)

    def check_cursor(name):
        query = f"role=AXCell;label={name}"
        result = app.in_app_step("row-input", query, f"read the cursor over {name}", "cursor")
        t.check(json.loads(result.stdout)["cursor"] == "pointingHand", f"{name} restores the pointing hand")

    app.select(f"role=AXCell;label={names[1]}")
    steps.wait_open(t, app, names[1])
    app.hover(f"role=AXCell;label={names[0]}")
    check_cursor(names[0])
    app.click(f"role=AXCell;label={names[0]}")
    steps.wait_open(t, app, names[0])
    check_cursor(names[0])
    app.hover(f"role=AXCell;label={names[1]}")
    check_cursor(names[1])
    capture(app, "sidebar-channel-after-click")


def fixture_database(t, filename):
    """Open only the account created inside this acceptance instance."""
    import sqlite3
    paths = list((t.root / "accounts").glob(f"*/{filename}"))
    t.check(len(paths) == 1, "the fixture has exactly one isolated account database")
    return sqlite3.connect(paths[0].as_uri() + "?mode=rw", uri=True, timeout=8)


@kit.row("V989", "Activity retries the same filtered search and failed clear, retaining selection and query", unlocked=True)
def retry_activity_operations(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Release planning", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Release planning")
    rail = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={rail['path']}")
    for body in ["Launch checklist", "Launch times", "Arrival notes"]:
        send(bob, room, {"msgtype": "m.text", "body": body, "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("all three live notifications", lambda: len(feed_rows(app)) == 3, 20)
    app.wait_for("select exactly these three", 12, role="AXCheckBox", exact="Select 3")
    capture(app, "activity-three-mentions")
    press_tab(t, app, "Mentions")
    app.press("role=AXCheckBox;exact=Unread only")
    app.press("role=AXButton;exact=Search activity")
    field = t.wait("the visible Activity query", lambda: local_search_field(app), 12)
    selector = f"path={field['path']}"
    app.set(selector, "Launch")
    t.wait("both retained matches", lambda: len(feed_rows(app)) == 2, 15)
    with fixture_database(t, "store.sqlite") as db:
        definition = db.execute("SELECT sql FROM sqlite_master WHERE type='view' AND name='activity_visible'").fetchone()[0]
        db.execute("DROP VIEW activity_visible")
        db.execute(definition + " AND abs(-9223372036854775808) > 0")
        db.commit()
        try:
            app.set(selector, "Launch check")
            app.wait_for("the local search failure", 15, role="AXStaticText", label="Couldn’t load activity")
            t.check(len(feed_rows(app)) == 1 and includes(app, ["Launch checklist"]), "the surviving match stays on screen")
            capture(app, "activity-search-retry")
        finally:
            db.execute("DROP VIEW activity_visible")
            db.execute(definition)
    app.press("role=AXButton;exact=Try Again")
    t.wait("successful retry for the existing query", lambda: includes(app, ["Launch checklist"]) and
           not app.find(role="AXButton", exact="Try Again", quick=True), 15)
    t.check(local_search_field(app).get("value") == "Launch check", "the original query is still in its field")
    press_tab(t, app, "Mentions")
    t.check(len(feed_rows(app)) == 1 and local_search_field(app).get("value") == "Launch check",
            "pressing the active tab retained its filters and query")
    capture(app, "activity-search-restored")
    app.press("role=AXCheckBox;exact=Select 1")
    with fixture_database(t, "inbox.sqlite") as db:
        db.execute("CREATE TRIGGER refuse_fixture_clear BEFORE INSERT ON command BEGIN SELECT RAISE(ABORT,'fixture refusal'); END")
        db.commit()
        try:
            app.press("role=AXButton;exact=Clear selected")
            app.wait_for("the local queue failure names Clear", 15, role="AXStaticText", label="Couldn’t clear the selected notifications.")
            app.wait_for("one selected item remains available", 10, role="AXStaticText", label="1 item selected on page.")
            capture(app, "activity-clear-retry")
        finally:
            db.execute("DROP TRIGGER refuse_fixture_clear")
    app.press("role=AXButton;exact=Try Again")
    t.wait("the selected notification was cleared", lambda: len(feed_rows(app)) == 0, 20)
    app.wait_for("the original search is empty", 12, role="AXHeading", label="No matching activity")
    capture(app, "activity-after-retrying-clear")
    app.resize(1280, 700)
    reset = app.wait_for("the explicit reset", 12, role="AXButton", exact="Show all activity")
    app.press(f"path={reset['path']}")
    t.wait("reset restores both remaining mentions", lambda: includes(app, ["Launch times", "Arrival notes"])
           and not (local_search_field(app) or {}).get("value"), 15)
    capture(app, "activity-after-explicit-reset")



@kit.row("V990", "Bulk read and Next Unread reach the only unread Activity on the second page", unlocked=True)
def unread_after_a_full_activity_page(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Build rotation", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Build rotation")
    tile = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={tile['path']}")
    def mention(number):
        send(bob, room, {"msgtype": "m.text", "body": f"Rotation handoff {number:02d}", "m.mentions": {"user_ids": [alice.user_id]}})
    for n in range(51):
        mention(n)
        if n % 10 == 0:
            t.wait(f"live mention {n}", lambda: includes(app, [f"Rotation handoff {n:02d}"]), 20)
    t.wait("all 51 occurrences synced", lambda: "51" in kit.name_of(activity_tile(app)), 20)
    # Reconstruct the persisted state of fifty individually read mentions, retaining the oldest as unread.
    with fixture_database(t, "store.sqlite") as db:
        db.execute("""INSERT OR REPLACE INTO activity_attention(occurrence_id, manual_read)
                      SELECT occurrence_id, 1 FROM activity_occurrence ORDER BY origin_ts DESC, occurrence_id DESC LIMIT 50""")
    def enter():
        press_tab(t, app, "DMs")
        t.wait("the unrelated DMs view", lambda: not feed_rows(app), 12)
        press_tab(t, app, "Mentions")
        t.wait("fifty read notifications on the first page", lambda: len(feed_rows(app)) == 50 and
               all(", Read," in kit.name_of(node) for node in feed_rows(app)), 20)
    enter()
    capture(app, "activity-first-fifty-read")
    app.press("role=AXCheckBox;exact=Select 50")
    offer = app.wait_for("the matching 51 groups can be selected", 12, role="AXButton", label="Select all 51")
    app.press(f"path={offer['path']}")
    app.wait_for("51 selected", 15, role="AXStaticText", label="51 items selected on page.")
    mark = app.wait_for("the unloaded unread member enables marking", 12, role="AXButton", exact="Mark selected as read")
    t.check(mark.get("enabled") is not False, "Mark as Read includes the unread member outside this page")
    capture(app, "activity-mark-all-fifty-one")
    app.press(f"path={mark['path']}")
    t.wait("all 51 occurrences are read in the store", lambda: unread_count(t) == 0, 20)
    with fixture_database(t, "store.sqlite") as db:
        db.execute("""UPDATE activity_attention SET manual_read=0, read_baseline=x'ffffffffffffffffffffffffffffffff'
                      WHERE occurrence_id=(SELECT occurrence_id FROM activity_occurrence ORDER BY origin_ts, occurrence_id LIMIT 1)""")
    enter()
    t.check(unread_count(t) == 1, "only the last member is unread")
    app.menu("Conversation/Next Unread")
    t.wait("Next Unread reaches the source exactly once",
           lambda: any("Rotation handoff 00" in kit.name_of(row) and "Detail open" in kit.name_of(row) for row in feed_rows(app)), 20)
    capture(app, "activity-next-unread-on-second-page")
    app.ax("menu", "Conversation/Next Unread", check=False)
    t.check(sum("Detail open" in kit.name_of(r) and "Rotation handoff 00" in kit.name_of(r) for r in feed_rows(app)) == 1,
            "a second Next Unread at the real end keeps the same detail")
    t.wait("the last block contains just one notification", lambda: app.find(role="AXCheckBox", exact="Select 1", quick=True), 12)
    app.press("role=AXCheckBox;exact=Select 1")
    app.wait_for("only the last member was selected", 12, role="AXStaticText", label="1 item selected on page.")
    capture(app, "activity-last-block-selection")


def unread_count(t):
    with fixture_database(t, "store.sqlite") as db:
        return db.execute("SELECT count(*) FROM activity_visible WHERE unread=1 AND cleared=0").fetchone()[0]


@kit.row("V991", "Activity distinguishes January dates, keeps its sort order, and restores a searched cleared view", unlocked=True)
def activity_calendar_and_cleared_search(t):
    from datetime import datetime, timezone
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Assembly", invite=[alice.user_id])
    alice.join(room)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Assembly")
    app.resize(1120, 690)
    tile = t.wait("Activity rail", lambda: activity_tile(app), 15)
    app.press(f"path={tile['path']}")
    for body in ["First January status", "Second January status"]:
        send(bob, room, {"msgtype": "m.text", "body": body, "m.mentions": {"user_ids": [alice.user_id]}})
        t.wait("the January notification arrived", lambda: includes(app, [body]), 15)
    year = datetime.now().year
    with fixture_database(t, "store.sqlite") as db:
        ids = db.execute("SELECT occurrence_id FROM activity_occurrence ORDER BY origin_ts, occurrence_id").fetchall()
        for row, date_year in zip(ids, (year - 1, year)):
            epoch = int(datetime(date_year, 1, 4, 12, tzinfo=timezone.utc).timestamp() * 1000)
            db.execute("UPDATE activity_occurrence SET origin_ts=? WHERE occurrence_id=?", (epoch, row[0]))
    press_tab(t, app, "Mentions")
    app.press("role=AXButton;exact=Activity settings")
    app.press("role=AXMenuItem;exact=Oldest first")
    t.wait("settings announces oldest first", lambda: any(
        n.get("identifier") == "activity-settings" and "Oldest first" in str(n.get("value"))
        for n in app.tree(30)), 15)
    t.wait("the older January notification leads", lambda: feed_rows(app) and "First January" in kit.name_of(feed_rows(app)[0]), 15)
    for density in ["Dense", "Detailed"]:
        app.press(f"role=AXRadioButton;exact={density}")
        capture(app, f"activity-january-{density.lower()}")
    row_action(t, app, "First January", "Clear")
    t.wait("only the current January remains", lambda: len(feed_rows(app)) == 1, 15)
    capture(app, "activity-one-with-history-note")
    app.press("role=AXButton;label=Filters")
    app.press("role=AXCheckBox;exact=Cleared items")
    app.in_app_step("keys", "role=AXCheckBox;exact=Cleared items", "dismiss the filters", "escape")
    t.wait("one cleared item displayed", lambda: len(feed_rows(app)) == 1 and includes(app, ["First January"]), 12)
    app.press("role=AXButton;exact=Search activity")
    t.wait("the cleared view search", lambda: local_search_field(app), 12)
    target = "id=activity-search"
    app.set(target, "Mira")
    app.wait_for("a search miss instead of an empty history", 12, role="AXHeading", label="No matching activity")
    capture(app, "activity-cleared-search-miss")
    app.set(target, "")
    t.wait("removing the search restores the cleared January notification", lambda: includes(app, ["First January"]), 15)
    capture(app, "activity-cleared-search-restored")


@kit.row("V992", "Arabic Activity uses measured toolbar and bulk labels at both widths", unlocked=True)
def localized_activity_toolbar(t):
    import hashlib
    import plistlib
    import shutil
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Release planning", invite=[alice.user_id])
    alice.join(room)
    # Install a test translation only inside this row's disposable copy, before its first launch.
    assert t.bundle.parent == t.app_folder and t.bundle != t.source
    locales = Path(__file__).resolve().parents[2] / "Tests/FabricDesignTests/Fixtures/Locales/ar.lproj"
    shutil.copytree(locales, t.bundle / "Contents/Resources/ar.lproj")
    info = t.bundle / "Contents/Info.plist"
    values = plistlib.loads(info.read_bytes())
    if "CFBundleLocalizations" in values:
        values["CFBundleLocalizations"] = sorted(set(values["CFBundleLocalizations"]) | {"ar"})
        info.write_bytes(plistlib.dumps(values))
    cert = t.folder / "fixture-cert"
    kit.run(["/usr/bin/codesign", "-d", f"--extract-certificates={cert}", str(t.source)])
    fingerprint = hashlib.sha1(Path(str(cert) + "0").read_bytes()).hexdigest().upper()
    kit.run(["/usr/bin/codesign", "--force", "--sign", fingerprint, "--preserve-metadata=identifier,entitlements,flags", str(t.bundle)])
    kit.run(["/usr/bin/codesign", "--verify", "--strict", str(t.bundle)])
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Release planning")
    for body in ["Prepare the release", "Review translations", "Package the build"]:
        send(bob, room, {"msgtype": "m.text", "body": body, "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("all three unread notifications", lambda: "3" in kit.name_of(activity_tile(app)), 15)
    app.quit()
    app = t.launch(agent=False, arguments=["-AppleLanguages", "(ar)", "-AppleLocale", "ar_QA", "-AppleInterfaceStyle", "Dark"])
    rail = app.wait_for("the Arabic Activity rail", 20, role="AXRadioButton", label="النشاط")
    app.press(f"path={rail['path']}")
    t.wait("the Activity feed loaded in Arabic", lambda: len(feed_rows(app)) == 3, 20)
    app.resize(1100, 700)
    app.wait_for("the full density selector", 10, role="AXRadioButton", exact="مكثّف")
    app.press("role=AXRadioButton;exact=مكثّف")
    capture(app, "activity-arabic-wide")
    app.resize(472, 500)
    more = app.wait_for("translated compact controls", 10, role="AXButton", label="المزيد من عناصر التحكم")
    capture(app, "activity-arabic-compact")
    menu = app.in_app_built_menu(f"path={more['path']}", "مكثّف", "the Arabic compact Activity menu")
    t.check(menu["checked"] == ["مكثّف"], "Dense is the single checked native density command before selection")
    app.resize(1100, 650)
    for _ in range(3):
        app.menu("View/Bigger")
    def settled(width):
        app.resize(width, 650)
        def rendered():
            shot = app.in_app_picture("toolbar-width", "the settled toolbar width")
            return abs(shot["width"] / shot["scale"] - width) < 0.6
        t.wait("the rendered window reached its requested width", rendered, 5, interval=0.15)
    low, high = 472, 1100
    while high - low > 1:
        width = (low + high) // 2
        settled(width)
        if app.find(role="AXRadioButton", exact="مكثّف", quick=True):
            high = width
        else:
            low = width
    for w, expanded in [(high, True), (low, False)]:
        settled(w)
        target = "مكثّف" if expanded else "المزيد من عناصر التحكم"
        app.wait_for("the appropriate complete control at the breakpoint", 10,
                     role="AXRadioButton" if expanded else "AXButton", label=target)
        capture(app, "activity-arabic-big-" + ("full" if expanded else "compact"))
    settled(472)
    button = app.wait_for("the translated count before selecting", 10, role="AXButton", label="تحديد")
    app.press("role=AXButton;exact=" + kit.name_of(button))
    app.wait_for("the translated bulk action", 12, role="AXButton", exact="تحديد كمقروء")
    capture(app, "activity-arabic-selected")


@kit.row("UX41", "An account with no conversations or spaces can return from the empty scope chooser", unlocked=True)
def no_activity_scopes(t):
    server = t.server()
    alice = server.register("alice")
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    app.press("role=AXRadioButton;label=Activity")
    app.press("role=AXButton;exact=Filters")
    app.press("role=AXButton;exact=Specific channel or section")
    app.wait_for("an empty account can return to filters", 12, role="AXStaticText", label="No conversations or sections available")
    capture(app, "activity-empty-scope-catalog", window_of="role=AXButton;exact=Back to filters")
    app.press("role=AXButton;exact=Back to filters")
    app.wait_for("the original notification type list", 12, role="AXCheckBox", exact="Mentions")

@kit.row("UX5", "Activity retains matching rows through six slow reads and opens the current match", unlocked=True)
def slow_activity_search(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Garden", invite=[alice.user_id])
    alice.join(room)
    app = launch(t, env={"FABRIC_SUITE_DELAY_ACTIVITY_SEARCH": "1"})
    steps.sign_in(t, app, server, alice)
    app.press("role=AXRadioButton;label=Activity")
    for word in ("Window cleaning", "Winter planting"):
        send(bob, room, {"msgtype": "m.text", "body": word, "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("both results start visible", lambda: len(feed_rows(app)) == 2, 15)
    app.press("role=AXButton;exact=Search activity")
    field = "role=AXTextField;exact=Search activity"
    for length in range(1, 7):
        value = "Winter"[:length]
        app.set(field, value)
        rows = feed_rows(app)
        t.check(any("Winter planting" in kit.name_of(row) for row in rows), f"the retained match is visible during the read for {value}")
        t.check(length < 4 or len(rows) == 1, f"non-matching actions leave with their row for {value}")
        if length in (1, 4, 6):
            capture(app, "activity-refining-" + value.lower())
    app.in_app_step("keys", "role=AXTable;exact=Activity notifications", "open the focused match during its delayed read", "down", "return")
    t.wait("only the surviving notification opened", lambda: any("Winter planting" in kit.name_of(r) and
           "Detail open" in kit.name_of(r) for r in feed_rows(app)), 12)
    capture(app, "activity-refined-detail")


@kit.row("UX34", "Two active Activity filters are visible and available at minimum width", unlocked=True)
def compact_active_filters(t):
    server = t.server()
    alice = server.register("alice")
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    app.press("role=AXRadioButton;label=Activity")
    app.press("role=AXButton;exact=Filters")
    for name in ("DMs", "Reactions"):
        app.press("role=AXCheckBox;exact=" + name)
    app.in_app_step("keys", "role=AXButton;exact=Specific channel or section", "close the active filters", "escape")
    app.resize(472, 480)
    app.wait_for("the compact control retains its active count", 10, role="AXButton", exact="Filters (2)")
    capture(app, "activity-compact-two-filters")
    app.press("role=AXButton;exact=Filters (2)")
    t.check(all(str(app.find(role="AXCheckBox", exact=n)["value"]).lower() in ("1", "true", "on") for n in ("DMs", "Reactions")),
            "both checked types remain reachable from the compact button")


@kit.row("UX12", "Reaction context identifies identically named DM, group and room sources with readable and unavailable previews", unlocked=True)
def reaction_previews(t):
    server = t.server()
    alice, bob, cara = (server.register(n) for n in ("alice", "bob", "cara"))
    name = "Garden planning"
    direct = bob.create_room(name, invite=[alice.user_id], direct=True)
    group = bob.create_room(name, invite=[alice.user_id, cara.user_id], direct=True)
    channel = bob.create_room(name, invite=[alice.user_id])
    for room in (direct, group, channel):
        alice.join(room)
    cara.join(group)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [direct, group]})
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    app.press("role=AXRadioButton;label=Activity")
    from rows_c2 import png, upload, send_media
    pixels = png(32, 32)
    image = send_media(alice, group, "m.image", "Garden.png", upload(alice, pixels, "image/png", "Garden.png"),
                       {"w": 32, "h": 32, "mimetype": "image/png", "size": len(pixels)})
    # This sender has a message whose cleartext never reached the receiving device.
    unreadable = send(alice, channel, {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "opaque",
                                      "session_id": "unavailable", "sender_key": "unavailable", "device_id": "OTHER"}, "m.room.encrypted")
    for room, item, mark in [(direct, alice.send_text(direct, "Pruning notes"), "🌱"), (group, image, "📷"), (channel, unreadable, "🌵")]:
        send(bob, room, {"m.relates_to": {"rel_type": "m.annotation", "event_id": item, "key": mark}}, "m.reaction")
    t.wait("the three rooms' reactions", lambda: includes(app, ["🌱", "📷", "🌵"]), 25)
    for mark, context, excerpt in [("🌱", "Reaction in your direct messages", "Pruning notes"),
                                   ("📷", "Reaction in group message", "Image"), ("🌵", "Reaction in Garden planning", "")]:
        words = kit.name_of(next(r for r in feed_rows(app) if mark in kit.name_of(r))).translate(kit.NAME_MARKS)
        t.check(context in words and excerpt.casefold() in words.casefold() and (excerpt or "🌵 to" not in words),
                f"the source, emoji and excerpt are legible: {words}")
    capture(app, "reaction-origin-and-missing-text")
    reaction = next(r for r in feed_rows(app) if "🌱" in kit.name_of(r))
    app.in_app_step("pointer", "id=" + reaction["identifier"], "hover the reaction", "128,24")
    app.wait_for("reaction hover actions", 10, role="AXButton", exact="More actions")
    t.check(not app.find(role="AXButton", exact="Mark as Unread", quick=True), "no unread action on hover")
    capture(app, "activity-reaction-hover")
    app.in_app_step("pointer", "off", "leave the reaction")
    row_action(t, app, "🌱", "More actions")
    app.wait_for("the reaction menu", 10, role="AXMenuItem", exact="Clear")
    t.check(not app.find(role="AXMenuItem", exact="Mark as Unread", quick=True), "no unread action in the menu")


@kit.row("UX101", "Activity shows readable encrypted DMs alongside plain DMs", unlocked=True)
def activity_dm_previews(t):
    import nio_peers

    server = t.server()
    alice, bob, cara = (server.register(name) for name in ("alice", "bob", "cara"))
    host = nio_peers.NioHost(t)
    signed = host.open(bob, device_name="Signed test laptop")
    signed.call("ext_ei_verify_identity", password=bob.password)
    unsigned = host.open(bob, device_name="Unsigned test phone")
    encrypted = bob.create_room("Encrypted DM", invite=[alice.user_id], direct=True, encrypted=True)
    plain = cara.create_room("Plain DM", invite=[alice.user_id], direct=True)
    for room in (encrypted, plain):
        alice.join(room)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct",
               {bob.user_id: [encrypted], cara.user_id: [plain]})
    app = launch(t)
    device = steps.sign_in(t, app, server, alice)
    t.wait("Alice's device keys", lambda: steps.keys_uploaded(alice, device), 60)
    t.wait("the unsigned phone to know Alice's device",
           lambda: device in unsigned.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)
    t.wait("the unsigned phone to have the encrypted DM", lambda: (unsigned.sync() or True)
           and encrypted in unsigned.call("joined_rooms").get("rooms", []), 40)
    app.press("role=AXRadioButton;label=Activity")

    first = "Plain DM preview here"
    second = "Encrypted DM from the unsigned phone"
    cara.send_text(plain, first)
    t.wait("the plain DM preview", lambda: includes(app, [first]), 25)
    unsigned.call("send_text", room=encrypted, body=second)
    t.wait("both readable DM previews in All", lambda: includes(app, [first, second]), 35)
    capture(app, "activity-readable-dm-previews")
    press_tab(t, app, "DMs")
    t.wait("both readable DM previews in DMs", lambda: includes(app, [first, second]), 20)

    cara.send_text(plain, "   ")
    t.wait("a status for the latest DM without a readable snippet",
           lambda: includes(app, ["Message preview unavailable", second]), 20)


@kit.row("UX30", "Spoken Activity rows and independently focused checkboxes identify their sender, source and state before long text", unlocked=True)
def named_activity_controls(t):
    server = t.server()
    alice, bob, cara = (server.register(n) for n in ("alice", "bob", "cara"))
    mapping = {}
    for peer in (bob, cara):
        room = peer.create_room(peer.localpart.title(), invite=[alice.user_id], direct=True)
        alice.join(room)
        mapping[peer.user_id] = [room]
    thread = bob.create_room("Garden", invite=[alice.user_id])
    alice.join(thread)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", mapping)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    app.press("role=AXRadioButton;label=Activity")
    for peer in (bob, cara):
        peer.send_text(mapping[peer.user_id][0], "Letter from " + peer.localpart)
    root = alice.send_text(thread, "Planting calendar")
    excerpt = "Long spring planting instructions"
    send(bob, thread, {"msgtype": "m.text", "body": excerpt + " and another paragraph" * 25,
                       "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}},
                       "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("both DM rows and the long mention", lambda: includes(app, ["Letter from bob", "Letter from cara", excerpt]), 20)
    row_action(t, app, "Letter from cara", "Mark as Read")
    row_action(t, app, excerpt, "Select notification")
    row = next(n for n in feed_rows(app) if excerpt in kit.name_of(n))
    spoken = kit.name_of(row)
    t.check(spoken.index("unread") < spoken.index(excerpt) and spoken.index("Checked") < spoken.index(excerpt), "checked and unread precede the excerpt")
    read = kit.name_of(next(n for n in feed_rows(app) if "Letter from cara" in kit.name_of(n)))
    t.check(read.index("Read") < read.index("Letter") and "Checked" not in read, "the read, unchecked DM identifies its state early")
    boxes = [n for n in app.tree(30) if n["role"] == "AXCheckBox" and "notification," in kit.name_of(n)]
    t.check(len(boxes) == 3 and len({kit.name_of(n) for n in boxes}) == 3, "all three notification checkboxes can be distinguished by name")
    for box in boxes:
        name = kit.name_of(box)
        app.ax("focus", f"path={box['path']}")
        t.check("bob" in name.lower() or "cara" in name.lower(), "focus names the sender: " + name)
    capture(app, "named-activity-checkboxes")
    # Activate the checkbox itself with Space and read its changed row's state.
    cara = next(box for box in boxes if "cara" in kit.name_of(box).lower())
    app.ax("focus", f"path={cara['path']}")
    t.note(app.ax("keys", "view-id=" + cara["identifier"], "space", backend="in-app").stdout)
    t.wait("only Cara's checkbox was added", lambda: any("Checked" in kit.name_of(n) and "Letter from cara" in kit.name_of(n)
           for n in feed_rows(app)), 6)
    capture(app, "checked-activity-names")


@kit.row("UX16", "The unread filter names itself in Home's gear, the DMs switch and Activity", unlocked=True)
def unread_destinations(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    dm = bob.create_room("Gardeners", invite=[alice.user_id], direct=True)
    alice.join(dm)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [dm]})
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    bob.send_text(dm, "Unread garden note")
    # Home finds unread conversations as Slack does, through the gear's Filter and sort card, whose row names the filter
    # in force after a tab; the gear then names it, the filter's name in isolation marks. DMs shows Slack's Unreads
    # switch; Activity keeps its own switch.
    def gear(*names):
        return next((n for n in app.tree() if n["role"] == "AXButton" and any(kit.named(n, name) for name in names)), None)

    for destination in ("Home", "DMs", "Activity", "Home"):
        app.press("role=AXRadioButton;label=" + destination)
        if destination == "Home":
            shown = t.wait("the list header's gear", lambda: gear("Filter", "Filter: Unreads"), 12)
            if not kit.named(shown, "Filter: Unreads"):
                app.in_app_built_menu("role=AXButton;exact=Manage my sidebar", "Filter and sort\tAll/Unreads", "the list header's gear")
            t.wait("the gear naming the filter", lambda: gear("Filter: Unreads"), 12)
        else:
            name = "Unreads" if destination == "DMs" else "Unread only"
            switch = app.wait_for("the named filter in " + destination, 12, role="AXCheckBox", exact=name)
            if str(switch["value"]) != "1":
                app.press("path=" + switch["path"])
            t.wait("the filter is selected", lambda: str((app.find(role="AXCheckBox", exact=name) or {}).get("value")) == "1", 6)
        if destination == "Activity":
            t.wait("the unread direct message is shown", lambda: includes(app, ["Unread garden note"]), 15)
        capture(app, "unread-only-" + destination.lower())


@kit.row("UX36", "Photo-less people use the same identity in Activity, DMs and the member list", unlocked=True)
def shared_person_picture(t):
    from rows_b23 import show_details, press_tab
    server = t.server()
    alice, bob, cara = (server.register(n) for n in ("alice", "bob", "cara"))
    origin = alice.create_room("Greenhouse roster")
    mapping = {}
    for person, name in [(bob, "Dev ❤️"), (cara, "🌱")]:
        person.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(person.user_id)}/displayname", {"displayname": name})
        dm = person.create_room("", invite=[alice.user_id], direct=True)
        alice.join(dm)
        mapping[person.user_id] = [dm]
        alice.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(origin)}/invite", {"user_id": person.user_id})
        person.join(origin)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", mapping)
    app = launch(t)
    steps.sign_in(t, app, server, alice)
    app.press("role=AXRadioButton;label=Activity")
    for peer in (bob, cara):
        peer.send_text(mapping[peer.user_id][0], "Garden note from " + peer.localpart)
    t.wait("both photo-less senders", lambda: includes(app, ["Garden note from bob", "Garden note from cara"]), 18)
    capture(app, "person-fallback-activity")
    app.press("role=AXRadioButton;exact=DMs")
    app.wait_for("the photo-less direct chat", 12, role="AXCell", label="Dev")
    capture(app, "person-fallback-dms")
    app.press("role=AXRadioButton;exact=Home")
    app.select("role=AXCell;label=Greenhouse roster")
    steps.wait_open(t, app, "Greenhouse roster")
    show_details(t, app, "Greenhouse roster")
    press_tab(t, app, "Members")
    app.wait_for("the photo-less gardener", 12, role="AXCell", label="Dev")
    capture(app, "person-fallback-members")


@kit.row("UX18", "A replied-to thread shows its new unread activity independently in both inbox densities", unlocked=True)
def replied_and_unread(t):
    from rows_b6 import send_in_thread
    from rows_polish_conversation import open_garden
    app, alice, room, (sam,) = open_garden(t, people=("Sam",))
    app.resize(1280, 750)
    app.press("role=AXRadioButton;label=Activity")
    root = alice.send_text(room, "Garden irrigation schedule")
    first = send_in_thread(sam, room, root, root, "Which day should we water?")
    row_action(t, app, "Which day", "More actions")
    app.press("role=AXMenuItem;exact=Reply in Thread")
    field = app.wait_for("the thread composer", 15, role="AXTextArea", label="Reply")
    app.set("path=" + field["path"], "Water on Sunday")
    app.in_app_step("keys", "path=" + field["path"], "send the thread reply", "return")
    t.wait("the replied status", lambda: any("Replied" in kit.name_of(n) for n in feed_rows(app)), 20)
    close = next((n for n in app.tree(32) if n["role"] == "AXButton" and kit.name_of(n) in ("Close Thread", "Close Activity detail")), None)
    if close: app.press("path=" + close["path"])
    def state(read):
        question = "Which day" if read else "Which section"
        response = "Replied" if read else "Replied to an earlier message"
        return next((n for n in feed_rows(app) if question in kit.name_of(n) and response in kit.name_of(n) and
                     (", Read" in kit.name_of(n) if read else "unread" in kit.name_of(n).lower())), None)
    def both(read):
        for density in ("Detailed", "Dense"):
            app.press("role=AXRadioButton;exact=" + density)
            node = t.wait("the same row exposes reply and read state", lambda: state(read), 15)
            t.note(kit.name_of(node))
            capture(app, "activity-replied-" + ("read-" if read else "unread-") + density.lower())
    both(True)
    send_in_thread(sam, room, root, first, "Which section needs more water?")
    both(False)


@kit.row("UX90", "Clearing a different row in detached Activity leaves the main window's reply and focus intact", unlocked=True)
def concurrent_activity_draft(t):
    from rows_polish_conversation import open_garden, editor
    app, alice, room, (sam,) = open_garden(t, people=("Sam",))
    app.resize(1280, 750)
    app.press("role=AXRadioButton;label=Activity")
    for text in ("Which plot is ready?", "When do we close?"):
        send(sam, room, {"msgtype": "m.text", "body": text, "m.mentions": {"user_ids": [alice.user_id]}})
    t.wait("two mentions", lambda: len(feed_rows(app)) == 2, 15)
    app.press("id=activity-manage-views")
    app.press("role=AXMenuItem;exact=Open Activity in New Window")
    def scoped(text, detached):
        tree = app.tree(32)
        win = next((n for n in tree if n["role"] == "AXWindow" and n["title"].startswith("Activity · ") == detached), None)
        if win:
            return next((n for n in tree if n["path"].startswith(win["path"] + "/") and
                         n.get("identifier", "").startswith("activity-row-") and text in kit.name_of(n)), None)
    main = t.wait("the main inbox row", lambda: scoped("Which plot", False), 10)
    app.ax("action", "path=" + main["path"], rows_b4_b5.action_name(main, "More actions"))
    app.press("role=AXMenuItem;exact=Reply in Thread")
    field = "role=AXTextArea;label=Reply"
    app.wait_for("the main reply editor", 15, role="AXTextArea", label="Reply")
    draft = "Hold the south plot until Friday"
    app.ax("keys", field, "text:" + draft, backend=backends.IN_APP)
    before = editor(app, field, "state")
    capture(app, "main-activity-draft-before-clear", window_of=field)
    detached = t.wait("the detached notification to clear", lambda: scoped("When do", True), 10)
    app.ax("action", "path=" + detached["path"], rows_b4_b5.action_name(detached, "Clear"))
    t.wait("the same clear reaches both windows", lambda: all(not scoped("When do", side) for side in (False, True)), 16)
    for side in (False, True):
        t.check(scoped("Which plot", side) is not None, "the original row remains in the account inbox")
    after = editor(app, field, "state")
    t.check(before["focused"] and after["focused"] and after["selection"] == before["selection"] and after["text"] == draft,
            "the main editor retained its own first responder, selection and unsent draft")
    capture(app, "main-activity-draft-after-clear", window_of=field)
    capture(app, "detached-activity-after-clear", window_of="role=AXWindow;label=Activity ·")
