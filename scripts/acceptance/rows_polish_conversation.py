"""Typing presence, reply excerpts and the Source dialog in real dummy-server conversations."""
import time

import backends
import kit
import matrix
import steps
from rows_a16 import message_cell
from rows_activity_inbox import capture, send
from rows_b9_b19 import set_typing, typing_texts


def open_garden(t, *, people=(), env=None):
    server = t.server()
    alice = server.register("alice")
    room = alice.create_room("Garden")
    members = []
    for index, name in enumerate(people):
        user = server.register(f"member{index}")
        user.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname", {"displayname": name})
        alice.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/invite", {"user_id": user.user_id})
        user.join(room)
        members.append(user)
    app = t.launch(agent=False, attention="attended", extra_env=env)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Garden")
    app.select("role=AXCell;label=Garden")
    steps.wait_open(t, app, "Garden")
    return app, alice, room, members


@kit.row("UX32", "Typing names fit the conversation and return after genuine silence", unlocked=True)
def typing_sessions(t):
    app, _, room, (alex, alexandra) = open_garden(t, people=("Alexandros", "Alexandra"))
    for user in [alex, alexandra]:
        set_typing(user, room, True, timeout_ms=90000)
    t.wait("both similarly named people are typing", lambda: any("Alexandros" in line and "Alexandra" in line
           for line in typing_texts(app)), 15)
    for width in (740, 620, 600, 472):
        app.resize(width, 600)
        capture(app, f"two-typing-{width}")
    for user in [alex, alexandra]:
        set_typing(user, room, False)
    t.wait("the strip goes quiet", lambda: not typing_texts(app, "Garden"), 15)
    capture(app, "room-silent")
    time.sleep(60)
    set_typing(alex, room, True)
    t.wait("the same person types in a later session", lambda: any("Alexandros" in line for line in typing_texts(app)), 15)
    set_typing(alex, room, True)
    capture(app, "typing-again-after-a-minute")


def message_action(t, app, subject, name, locate=None):
    locate = locate or (lambda: message_cell(app, subject))
    def act(query, cell):
        action = next((a for a in cell.get("actions", []) if a.splitlines()[0].removeprefix("Name:").casefold() == name.casefold()), None)
        if action:
            app.ax("action", query, action)
        else:
            app.in_app_menu(query, name, "the transcript message's menu")
    t.wait(f"the message {subject}", locate, 15)
    kit.act_on_message(app, subject, locate, act,
                       gone=f"the source message {subject} must remain in this room")


@kit.row("UX55", "Event source preserves each reading position and acknowledges copying without moving controls", unlocked=True)
def inspect_source(t):
    app, _, room, (sam,) = open_garden(t, people=("Sam",), env={"FABRIC_SUITE_PRIVATE_PASTEBOARD": "1"})
    title = "Selected garden event"
    send(sam, room, {"msgtype": "m.text", "body": title, "com.example.samples": [
        {"index": i, "name": f"Observation {i:04d} from the greenhouse"} for i in range(800)]})
    message_action(t, app, title, "View source")
    original_copy = "role=AXButton;exact=Copy Original"
    app.wait_for("the source inspector", 15, role="AXButton", exact="Copy Original")
    def mode(name):
        choice = next(n for n in app.tree(30) if kit.name_of(n) == name and n['role'] != 'AXStaticText')
        app.press(f"path={choice['path']}")
    def reading():
        area = next(n for n in app.tree(30) if n["role"] == "AXTextArea" and "Observation" in str(n.get("value", "")))
        scroll_parent = area["path"].rsplit("/", 1)[0]
        bar = next(n for n in app.tree(30) if n["role"] == "AXScrollBar" and n["path"].startswith(scroll_parent + "/"))
        return area, bar, float(bar["value"])
    def copy(where):
        before = app.find(role="AXButton", exact="Copy Original") or app.find(role="AXButton", exact="Copied")
        app.press(f"path={before['path']}")
        after = app.wait_for("the local copy confirmation", 8, role="AXButton", exact="Copied")
        t.check(before["frame"] == after["frame"], f"the copy button kept its frame in {where}")
        capture(app, f"source-{where.lower()}-copied")
        app.press("role=AXButton;exact=Copied")
    def move(name, count):
        area, bar, _ = reading()
        capture(app, f"source-{name.lower()}-initial")
        viewport = bar["path"].rsplit("/", 1)[0]
        app.scroll(f"path={viewport}", by=1200, times=count)
        def deep():
            fraction = reading()[2]
            return fraction if fraction > 0.05 else None
        value = t.wait(f"a scrolled {name} document", deep, 8)
        return value
    positions = {}
    for name, count in [("Formatted", 9), ("Original", 3)]:
        if name == "Original":
            mode(name)
        positions[name] = move(name, count)
        copy(name)
    for name in ["Formatted", "Original"]:
        mode(name)
        t.check(abs(reading()[2] - positions[name]) < 0.002, f"{name} returned to scroll fraction {positions[name]}")
        capture(app, f"source-{name.lower()}-restored")


@kit.row("UX44", "DM previews prefer a reply's own words and reply excerpts use the same names as the transcript", unlocked=True)
def reply_previews(t):
    server = t.server()
    alice, sam = server.register("alice"), server.register("sam")
    room = sam.create_room("Garden discussion", invite=[alice.user_id], direct=True)
    alice.join(room)
    sam.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(sam.user_id)}/displayname", {"displayname": "Sam Green"})
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct",
               {sam.user_id: [room]})
    original = alice.send_text(room, "First line\nSecond line\nThird line\nFourth line")
    send(sam, room, {"msgtype": "m.text", "body": "> First line\n> Second line\n> Third line\n> Fourth line\n\nYes",
                     "format": "org.matrix.custom.html",
                     "formatted_body": "<blockquote>First line<br>Second line<br>Third line<br>Fourth line</blockquote><p>Yes</p>",
                     "m.relates_to": {"m.in_reply_to": {"event_id": original}}})
    app = t.launch(agent=False, attention="attended")
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Garden discussion")
    app.press("role=AXRadioButton;label=DMs")
    dm = app.wait_for("the latest DM shows its own reply", 20, role="AXCell", label="Yes")
    t.check("First line" not in kit.name_of(dm), "the quoted original is absent from the direct message preview")
    capture(app, "dm-reply-authored")
    app.select(f"path={dm['path']}")
    steps.wait_open(t, app, "Garden discussion")
    for user, identity, tag in [(sam.user_id, "Sam Green", "known"), ("@unknown:west.example", "@unknown:west.example", "unknown")]:
        send(sam, room, {"msgtype": "m.text", "body": user, "format": "org.matrix.custom.html",
                         "formatted_body": f'<a href="https://matrix.to/#/{user}">{user}</a>', "m.mentions": {"user_ids": [user]}})
        def mentioned_cell():
            tree = app.tree(32)
            link = next((n for n in tree if n["role"] == "AXLink" and identity in kit.name_of(n)), None)
            if link:
                return next((n for n in reversed(tree) if n["role"] == "AXCell" and link["path"].startswith(n["path"] + "/")
                             and any(a.startswith("Name:Reply\n") for a in n.get("actions", []))), None)
        message_action(t, app, identity, "Reply", locate=mentioned_cell)
        app.wait_for("the composer replies", 15, role="AXButton", label="Cancel Reply")
        capture(app, f"reply-mention-{tag}")
        group = next((kit.name_of(n) for n in app.tree(32) if n["role"] == "AXGroup" and "Replying to" in kit.name_of(n)), "")
        excerpt = group.partition(": ")[2]
        t.check(identity in excerpt, f"the composer excerpt names {identity}: {excerpt}")
        app.press("role=AXButton;label=Cancel Reply")
