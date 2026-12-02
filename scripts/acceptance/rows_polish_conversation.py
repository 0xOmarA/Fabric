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
        app.press(f"path={before['path']}")  # not a message: Copy Original in the inspector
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


def editor(app, field, *operation):
    import json
    return json.loads(app.ax("text-input", field, *operation, backend=backends.IN_APP).stdout)


@kit.row("UX61", "A pasted parenthesized URL and its typed sentence punctuation remain separate in the sent message", unlocked=True)
def pasted_link(t):
    app, alice, room, _ = open_garden(t, env={"FABRIC_SUITE_PRIVATE_PASTEBOARD": "1"})
    field = "role=AXTextArea;label=Message Garden"
    url = "https://example.org/wiki/Example_(garden)"
    intro = "Reference: "
    app.ax("keys", field, "text:" + intro, backend=backends.IN_APP)
    editor(app, field, "paste", url)
    app.ax("keys", field, ".", backend=backends.IN_APP)
    expected = intro + url + "."
    t.check(editor(app, field, "state")["text"] == expected, "typing a period leaves the complete URL and one sentence mark")
    capture(app, "composer-pasted-url")
    app.ax("keys", field, "return", backend=backends.IN_APP)
    t.wait("the exact visible text was sent", lambda: any(e.get("content", {}).get("body") == expected for e in alice.messages(room)), 12)
    cell = t.wait("the sent URL row", lambda: message_cell(app, expected), 15)
    links = [n for n in app.tree(30) if n["role"] == "AXLink" and n["path"].startswith(cell["path"] + "/")]
    if not links:
        links = [n for n in app.tree(30) if n["role"] == "AXLink" and url in str(n)]
    t.check(any(url in (n.get("url"), n.get("value"), kit.name_of(n)) for n in links), f"the exposed link omits the period: {links}")
    capture(app, "transcript-pasted-url")


@kit.row("UX62", "One Undo and Redo affect only the selected two words' bold formatting", unlocked=True)
def undo_format(t):
    app, _, _, _ = open_garden(t)
    field = "role=AXTextArea;label=Message Garden"
    words = "The garden is open."
    app.ax("keys", field, "text:" + words, backend=backends.IN_APP)
    editor(app, field, "select", "4", "9")
    for key, bold, name in (("cmd+b", True, "bold"), ("cmd+z", False, "undo"), ("cmd+shift+z", True, "redo")):
        t.note(str(editor(app, field, "state")))
        t.note(app.ax("keys", field, key, backend=backends.IN_APP).stdout)
        state = editor(app, field, "state")
        t.check(state["text"] == words and state["selection"] == [4,9] and bool(state["bold"]) == bold,
                f"{name} preserves the two selected words and only changes formatting: {state}")
        capture(app, "composer-format-" + name)


@kit.row("UX63", "Room and thread Return confirm input-method text without sending during a metadata change", unlocked=True)
def input_method(t):
    check_input_method(t, newline=False)


@kit.row("UX63N", "Confirm marked text when Return inserts a newline and Command-Return sends", unlocked=True)
def input_method_newline(t):
    # Clear the real local Send shortcut exactly as the keyboard preference pane stores it.
    import json
    assignment = json.dumps({"keys": {"composer.send": []}, "clicks": {}})
    kit.run(["/usr/bin/defaults", "write", t.identity, "FabricShortcutBindings", "-data", assignment.encode().hex()])
    check_input_method(t, newline=True)


def check_input_method(t, newline):
    app, alice, room, (sam,) = open_garden(t, people=("Sam",))
    original = "Choose a seed variety"
    sam.send_text(room, original)
    for thread, initial, candidate in [(False, "Today ", "日本語"), (True, "Tomorrow ", "花園")]:
        if thread:
            from rows_b6 import reply_in_thread, thread_composer
            reply_in_thread(t, app, original)
            t.wait("the thread input", lambda: thread_composer(app), 20)
        field = "role=AXTextArea;label=Reply" if thread else "role=AXTextArea;label=Message Garden"
        app.ax("keys", field, "text:" + initial, backend=backends.IN_APP)
        active = editor(app, field, "mark", candidate)
        t.check(active["marked"], "the native editor holds the active input-method candidate")
        eventpath = f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.topic"
        topic = "Planting " + candidate
        alice.call("PUT", eventpath, {"topic": topic})
        t.wait("the remote topic reached Fabric", lambda: topic in app.ax("audit", backend=backends.OUTSIDE).stdout, 16)
        renamed = "Garden " + candidate
        alice.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.name", {"name": renamed})
        steps.wait_listed(t, app, renamed)
        t.check(editor(app, field, "state")["marked"], "both the remote topic and rename leave the candidate active")
        suffix = ("thread" if thread else "room") + ("-newline" if newline else "")
        capture(app, "marked-" + suffix)
        app.ax("keys", field, "return", backend=backends.IN_APP)
        committed = editor(app, field, "state")
        expected = initial + candidate
        t.check(not committed["marked"] and committed["text"] == expected, f"Return commits one candidate: {committed}")
        def sent():
            return [e for e in alice.messages(room) if e.get("type") == "m.room.message" and expected in e.get("content", {}).get("body", "")]
        t.check(not sent(), "confirming this candidate sends no Matrix message")
        capture(app, "committed-" + suffix)
        if newline:
            app.ax("keys", field, "return", backend=backends.IN_APP)
            t.check(editor(app, field, "state")["text"] == expected + "\n" and not sent(),
                    "the regular Return inserted a newline without sending")
        app.ax("keys", field, "cmd+return" if newline else "return", backend=backends.IN_APP)
        t.wait("only the subsequent explicit send creates a message", lambda: len(sent()) == 1, 12)


@kit.row("UX94", "A labelled image keeps its inspected point through resize and display changes; Fit shows every corner", unlocked=True)
def zoomed_picture(t):
    import json
    from rows_c2 import upload, send_media, viewer_picture, picture_row, press_viewer
    app, _, room, (sam,) = open_garden(t, people=("Sam",), env={"FABRIC_WINDOW_SCREEN": "system"})
    name = "Garden-grid.png"
    tiles = []
    colors = ("#2c515b", "#876a4c", "#345d44", "#76565c")
    for row in range(6):
        for column in range(8):
            x, y = column * 200, row * 200
            tiles.append(f'<rect x="{x}" y="{y}" width="200" height="200" fill="{colors[(row+column)%4]}" stroke="white"/>'
                         f'<text x="{x+55}" y="{y+115}" fill="white" font-family="Helvetica" font-size="54">{chr(65+row)}{column+1}</text>')
    svg, bitmap = t.folder / "grid.svg", t.folder / name
    svg.write_text('<svg xmlns="http://www.w3.org/2000/svg" width="1600" height="1200">' + ''.join(tiles) + '</svg>')
    kit.run(["/usr/bin/sips", "-s", "format", "png", str(svg), "--out", str(bitmap)])
    data = bitmap.read_bytes()
    mxc = upload(sam, data, "image/png", name)
    send_media(sam, room, "m.image", name, mxc, {"mimetype": "image/png", "w": 1600, "h": 1200, "size": len(data)})
    def cell():
        return picture_row(app.tree(), name)
    source = t.wait("the uploaded image on its message", cell, 20)
    kit.act_on_message(app, "open the grid", cell, lambda query, node: app.ax("action", query, next(
        action for action in node["actions"] if action.startswith("Name:Open"))), last_seen=source["path"])
    def state():
        picture = viewer_picture(app, name)
        return app.drawn("role=AXImage;label=" + name, "the grid's viewport") if picture else None
    t.wait("the fitted grid", lambda: (p := viewer_picture(app, name)) and "fitted" in p["description"], 20)
    capture(app, "grid-fit-initial")
    for _ in range(4):
        press_viewer(app, "Zoom In")
    def midpoint():
        x, y, w, h = state()["viewport"]
        return x + w / 2, y + h / 2
    field = "role=AXGroup;label=image viewer"
    app.ax("keys", field, "right", "right", "down", backend=backends.IN_APP)
    anchor, zoom = midpoint(), state()["zoom"]
    capture(app, "grid-at-anchor")
    app.resize(790, 580)
    def anchored():
        center = midpoint()
        return abs(anchor[0]-center[0]) <= 2 and abs(anchor[1]-center[1]) <= 2 and abs(state()["zoom"]-zoom) < 0.01
    t.wait("the resized grid keeps its center point and zoom", anchored, 8)
    capture(app, "grid-after-resize")
    for display in ("builtin", "external"):
        moved = kit.drive(["restore-frame", str(app.pid), display])
        if moved.returncode == 3 and "display unavailable" in moved.stderr:
            t.note("No attached " + display + " display")
            continue
        t.check(moved.returncode == 0, "placed the isolated grid on " + display)
        expected = json.loads(moved.stdout)
        def placed():
            current = json.loads(kit.drive(["restore-frame", str(app.pid), "read"]).stdout)
            if all(abs(a - b) <= 1 for a, b in zip(current, expected)): return True
            kit.drive(["restore-frame", str(app.pid), display])
            return False
        t.wait("the target display's frame", placed, 10)
        t.wait("the labelled point remains centered on " + display, anchored, 10)
        capture(app, "grid-on-" + display)
    press_viewer(app, "Zoom to Fit")
    for width in (600, 1050):
        app.resize(width, 640)
        t.wait("all four corners inside the fit viewport", lambda: state()["viewport"][2] >= 1598 and
               state()["viewport"][3] >= 1198, 6)
        capture(app, "grid-fit-" + str(width))


@kit.row("UX82", "The same saved paragraph, selection and reading line return after two room switches and relaunch", unlocked=True)
def draft_place(t):
    app, alice, room, _ = open_garden(t)
    second = "Toolshed"
    alice.create_room(second)
    steps.wait_listed(t, app, second)
    query = "role=AXTextArea;label=Message Garden"
    other = "role=AXTextArea;label=Message Toolshed"
    text = "\n".join(f"Garden paragraph {n:02d}. The early seedlings need another hour of sunshine." for n in range(32))
    # These are native text and newline key events, not a value injected into the text view.
    lines = text.splitlines()
    keys = []
    for index, line in enumerate(lines):
        if index: keys.append("shift+return")
        keys.append("text:" + line)
    app.ax("keys", query, *keys, backend=backends.IN_APP)
    at = text.index("paragraph 14")
    editor(app, query, "select", str(at), "9")
    reference = editor(app, query, "state")
    t.check(reference["text"] == text and 0 < reference["firstVisible"] <= at, f"the selected paragraph is inside the long document: {reference['firstVisible']}")
    capture(app, "draft-before-leaving")
    def choose(name):
        app.select("role=AXCell;label=" + name)
        steps.wait_open(t, app, name)
    last = None
    def same():
        nonlocal last
        result = editor(app, query, "state")
        now = (len(result["text"]), result["selection"], result["firstVisible"])
        if last != now:
            t.note(f"Restored length, selection and top character {now}; expected {len(text)}, {reference['selection']}, {reference['firstVisible']}")
            last = now
        return result["text"] == text and result["selection"] == reference["selection"] and abs(result["firstVisible"] - reference["firstVisible"]) <= 1
    for cycle in (1, 2):
        choose(second)
        if cycle == 1:
            t.wait("the second conversation accepts typing", lambda: app.ax("keys", other, "text:An independent draft", backend=backends.IN_APP, check=False).returncode == 0, 8)
        else:
            t.wait("the other room kept only its own draft", lambda: editor(app, other, "state")["text"] == "An independent draft", 12)
        choose("Garden")
        t.wait("the room returns to its saved paragraph", same, 12)
        capture(app, f"draft-return-{cycle}")
    app.quit()
    app = t.launch(agent=False, attention="attended")
    steps.wait_listed(t, app, "Garden")
    choose("Garden")
    t.wait("the restarted process restored the same text, selection and reading line", same, 15)
    capture(app, "draft-after-relaunch")


@kit.row("UX76", "A selected member remains in view after renaming; each member speaks their own presence once", unlocked=True)
def reading_members(t):
    from rows_b23 import show_details, press_tab
    names = [f"Gardener {n:02d}" for n in range(28)]
    app, alice, room, people = open_garden(t, people=names)
    for person, presence in zip(people, ("online", "offline")):
        person.call("PUT", f"/_matrix/client/v3/presence/{matrix.quote(person.user_id)}/status", {"presence": presence})
    show_details(t, app, "Garden")
    press_tab(t, app, "Members")
    def find(person):
        return next((n for n in app.tree(32) if n["role"] == "AXCell" and person in kit.name_of(n)), None)
    target = names[10]
    cell = t.wait("the fourth gardener", lambda: find(target), 15)
    app.select("path=" + cell["path"])
    def active(person):
        node = find(person)
        if not node: return None
        table = next(n for n in app.tree(32) if n["role"] == "AXTable" and node["path"].startswith(n["path"] + "/"))
        index = int(node["path"][len(table["path"])+1:].split("/")[0])
        selected = app.drawn("role=AXTable;label=" + kit.name_of(table), "selected member")["selectedRows"]
        scroll = next(n for n in app.tree(32) if n["role"] == "AXScrollArea" and table["path"].startswith(n["path"] + "/"))
        _, top, _, height = scroll["frame"]
        return index if index in selected and top <= node["frame"][1] < top + height else None
    before = t.wait("a selected visible gardener", lambda: active(target), 10)
    capture(app, "member-before-remote-rename")
    new_name = "Zinnia, previously Gardener 10"
    person = people[10]
    person.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(person.user_id)}/displayname", {"displayname": new_name})
    t.wait("the remote name arrived and retained selection", lambda: active(new_name), 15)
    # The member list sorts by canonical ID within a role. A departure ahead of the rename changes its index.
    people[0].call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/leave", {})
    t.wait("the renamed member still selected and visible at their new index", lambda: (i := active(new_name)) and i != before, 20)
    capture(app, "member-after-remote-rename")
    # Bring the first names back into the viewport to inspect the three presence presentations.
    from rows_b9_b19 import set_presence
    set_presence(people[11], "online")
    set_presence(people[12], "offline")
    # Invitations have no subscribed presence. Their canonical identities remain named.
    unknown = "@new-gardener:localhost"
    alice.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/invite", {"user_id": unknown})
    first = t.wait("the first remaining gardener", lambda: find(names[11]), 10)
    app.select("path=" + first["path"])
    for name, status in ((names[11], "online"), (names[12], "offline"), (unknown, None)):
        node = t.wait("the member's presence", lambda: (n := find(name)) and (status is None or status in kit.name_of(n).lower()) and n, 12)
        label = kit.name_of(node)
        t.check((label.lower().count(status) == 1) if status else all(s not in label.lower() for s in ("online", "offline")), "member row: " + label)
        dots = [n for n in app.tree(32) if n["path"].startswith(node["path"] + "/") and n["role"] == "AXImage" and
                any(s in kit.name_of(n).lower() for s in ("online", "offline", "presence"))]
        t.check(not dots, "the presence indicator adds no accessibility stop")
    capture(app, "member-list-presence")


@kit.row("UX83", "A remote reaction and receipt preserve a partially typed inline edit and its selection", unlocked=True)
def editing_through_refresh(t):
    app, alice, room, (sam,) = open_garden(t, people=("Sam",))
    original = "The gardening crew meets on Tuesday."
    event = alice.send_text(room, original)
    t.wait("the editable message arrives", lambda: message_cell(app, original), 15)
    field = "role=AXTextArea;label=Edit message"
    message_action(t, app, original, "Edit")
    app.wait_for("the inline editor", 15, role="AXTextArea", label="Edit message")
    editor(app, field, "select", str(original.index("meets")), "5")
    app.ax("keys", field, "text:gathers", backend=backends.IN_APP)
    before = original.replace("meets", "gathers")
    day = before.index("Tuesday")
    editor(app, field, "select", str(day), "7")
    capture(app, "inline-edit-before-reaction")
    send(sam, room, {"m.relates_to": {"rel_type": "m.annotation", "event_id": event, "key": "🌻"}}, "m.reaction")
    sam.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(event)}", {})
    from rows_activity_inbox import fixture_database
    def refreshed():
        with fixture_database(t, "store.sqlite") as db:
            return db.execute("SELECT count FROM reaction_aggregate JOIN event_ref ON event_nid=target_nid WHERE event_id=? AND key_norm=?",
                              (event, "🌻")).fetchone() and db.execute("SELECT 1 FROM receipt JOIN event_ref USING(event_nid) WHERE event_id=?", (event,)).fetchone()
    t.wait("the remote reaction and receipt reached the edited event", refreshed, 12)
    state = editor(app, field, "state")
    t.check(state["focused"] and state["text"] == before and state["selection"] == [day, 7], "the same editor retained its contents, focus and selection")
    capture(app, "inline-edit-after-reaction")
    app.ax("keys", field, "text:Thursday", backend=backends.IN_APP)
    app.press("role=AXButton;exact=Save")
    def replacements():
        return [e["content"]["m.new_content"]["body"] for e in sam.messages(room) if e.get("content", {}).get("m.relates_to", {}).get("event_id") == event and
                "m.new_content" in e.get("content", {})]
    t.wait("one correct edit reached the peer", lambda: replacements() == [before.replace("Tuesday", "Thursday")], 12)
    capture(app, "saved-edit-after-reaction")


@kit.row("UX84", "Rapidly alternating two threads keeps a separate unsent reply under each root", unlocked=True)
def distinct_thread_drafts(t):
    from rows_b6 import reply_in_thread
    app, _, room, (sam,) = open_garden(t, people=("Sam",))
    threads = [("Irrigation schedule", "Water the south beds first"), ("Tomato seedlings", "Bring the spare trays")]
    query = "role=AXTextArea;label=Reply"
    for root, _ in threads: sam.send_text(room, root)
    for root, draft in threads:
        reply_in_thread(t, app, root)
        t.wait("the reply field accepts typing", lambda: app.ax("keys", query, "text:" + draft, backend=backends.IN_APP, check=False).returncode == 0, 6)
        app.press("role=AXButton;exact=Close Thread")
    for visit, (root, draft) in enumerate(threads * 2):
        reply_in_thread(t, app, root)
        t.wait("the saved reply belongs to " + root, lambda: editor(app, query, "state")["text"] == draft, 8)
        if visit >= 2: capture(app, "independent-thread-draft-" + str(visit))
        app.press("role=AXButton;exact=Close Thread")
    t.check(all(e.get("content", {}).get("body") not in {d for _, d in threads} for e in sam.messages(room)), "both drafts stayed local")


@kit.row("UX95", "The focused video scrubber stays available through an idle interval and seeks by keyboard", unlocked=True)
def playback_focus(t):
    from rows_c2 import upload, send_media, video_mp4, media_rows
    app, _, room, (sam,) = open_garden(t, people=("Sam",))
    name = "Greenhouse time lapse.mp4"
    data = video_mp4(t.folder, seconds=30)
    t.check(bool(data), "a 30-second silent test pattern was generated")
    uri = upload(sam, data, "video/mp4", name)
    send_media(sam, room, "m.video", name, uri, {"mimetype": "video/mp4", "duration": 30000, "w": 320, "h": 240, "size": len(data)})
    def cell(): return next(iter(media_rows(app, "Sam", "Video")), None)
    source = t.wait("the uploaded movie", cell, 15)
    t.note("Movie actions: " + str(source["actions"]))
    kit.act_on_message(app, "open the greenhouse movie", cell, lambda query, node: app.ax("action", query, next(
        action for action in node["actions"] if action.startswith("Name:Open"))), last_seen=source["path"])
    def controls(): return [n for n in app.tree(45) if n["role"] in ("AXSlider", "AXButton") and n.get("frame")]
    def scrub():
        return next((n for n in controls() if n["role"] == "AXSlider" and "volume" not in kit.name_of(n).lower()), None)
    app.wait_for("the native playback position", 20, role="AXSlider", label="Playback position")
    capture(app, "video-controls-before-focus")
    slider = t.wait("the accessible playback position", scrub, 15)
    t.note("Playback control: " + str({k: slider.get(k) for k in ("title", "description", "value", "identifier")}))
    pause = next((b for b in controls() if kit.name_of(b).lower() == "pause"), None)
    if pause: app.press("path=" + pause["path"])
    app.ax("focus", "path=" + scrub()["path"])
    capture(app, "focused-video-controls")
    time.sleep(6)
    idle = scrub()
    t.check(idle is not None and idle["frame"][2] > 20, "the seek control is visible after six idle seconds")
    capture(app, "idle-video-controls")
    query = "role=AXSlider;label=" + kit.name_of(idle)
    old = idle.get("value")
    t.note(app.ax("keys", query, "right", backend=backends.IN_APP).stdout.strip())
    t.note("Value after Right: " + str(scrub().get("value")))
    t.wait("the focused scrubber advanced by keyboard", lambda: (s := scrub()) and s.get("value") != old, 6)
    capture(app, "adjusted-video-controls")


@kit.row("UX91", "Back and Forward remain usable when a previously visited room revokes access", unlocked=True)
def unavailable_history(t):
    app, alice, _, (sam,) = open_garden(t, people=("Sam",))
    visited = {}
    for title in ("Nursery", "Tool library"):
        rid = sam.create_room(title, invite=[alice.user_id])
        alice.join(rid)
        visited[title] = rid
        steps.wait_listed(t, app, title)
        app.select("role=AXCell;label=" + title)
        steps.wait_open(t, app, title)
    sam.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(visited['Nursery'])}/ban", {"user_id": alice.user_id, "reason": "Membership revoked"})
    from rows_activity_inbox import fixture_database
    def revoked():
        with fixture_database(t, "store.sqlite") as db:
            return db.execute("SELECT membership FROM room_member JOIN room_ref USING(room_nid) WHERE room_id=? AND user_id=?", (visited["Nursery"], alice.user_id)).fetchone()
    t.wait("the local store knows the revoked membership", lambda: revoked() and revoked()[0] != 1, 15)
    app.press("role=AXButton;exact=Back")
    def readable():
        if steps.conversation(app).is_of("Garden"): return "Garden"
        words = " ".join(app.texts()).lower()
        if "nursery" in words and any(term in words for term in ("removed", "access", "left", "banned", "no longer")): return "Nursery"
        return None
    t.note("After Back: " + " | ".join(app.texts())[-1800:])
    landing = t.wait("a valid conversation or an explanation of revoked access", readable, 12)
    capture(app, "back-after-revoked-access")
    app.press("role=AXButton;exact=Back")
    t.note("Second Back: " + " | ".join(app.texts())[-1500:])
    steps.wait_open(t, app, "Garden")
    app.press("role=AXButton;exact=Forward")
    if landing == "Nursery" and not steps.conversation(app).is_of("Tool library"):
        t.wait("Forward explains the held room", readable, 10)
        app.press("role=AXButton;exact=Forward")
    steps.wait_open(t, app, "Tool library")
    capture(app, "forward-after-revoked-access")


@kit.row("UX72", "Reaction counts can change under a stationary click without changing its emoji", unlocked=True)
def steady_reaction(t):
    from rows_b4_b5 import own_reaction
    app, alice, room, (sam, pat) = open_garden(t, people=("Sam", "Pat"))
    target = sam.send_text(room, "Seed orders")
    def add(user, key):
        return send(user, room, {"m.relates_to": {"rel_type": "m.annotation", "event_id": target, "key": key}}, "m.reaction")
    def badge(name, count):
        return next((n for n in app.tree(32) if n["role"] == "AXButton" and name in kit.name_of(n).lower()
                     and str(count) in kit.name_of(n) and n["frame"][2] > 0), None)
    add(sam, "👍")
    add(pat, "🎉")
    point = t.wait("the second reaction chip", lambda: badge("party popper", 1), 15)
    x, y, w, h = point["frame"]
    middle = x + w/2, y + h/2
    app.hover("path=" + point["path"])
    capture(app, "reaction-before-two-count-changes")
    add(sam, "🎉")
    add(pat, "👍")
    updated = t.wait("both reaction counts arrive", lambda: badge("thumbs up", 2) and badge("party popper", 2), 15)
    x, y, w, h = updated["frame"]
    t.check(x <= middle[0] < x+w and y <= middle[1] < y+h, "the same emoji still occupies the stationary pointer position")
    capture(app, "reaction-after-two-count-changes")
    offset = app.point((middle[0]-x, middle[1]-y))
    t.note("Stationary hit: " + app.ax("first-click", "path=" + updated["path"], offset, backend=backends.IN_APP).stdout[-600:])
    app.ax("first-click", "path=" + updated["path"], offset, "press-release", backend=backends.IN_APP)
    t.wait("one click sent the intended emoji", lambda: own_reaction(sam, room, alice.user_id, target, "🎉"), 15)
    t.check(not own_reaction(sam, room, alice.user_id, target, "👍"), "the first chip received no reaction from this user")

@kit.row("UX88", "Copying a multiline selection returns identical bytes after a burst of remote messages", unlocked=True)
def message_selection(t):
    import json
    app, _, room, (sam,) = open_garden(t, people=("Sam",), env={"FABRIC_SUITE_PRIVATE_PASTEBOARD": "1"})
    selected = "Keep the greenhouse at 18°C.\nWater the north beds 🌻 at dawn."
    prefix = "Logbook for today\n"
    event = sam.send_text(room, prefix + selected + "\nCheck again tomorrow.")
    t.wait("the multiline original", lambda: message_cell(app, "Logbook for today"), 12)
    def copied(*args):
        return json.loads(app.ax("body-selection", event, *args, backend=backends.IN_APP).stdout)["text"]
    actual = copied(str(len(prefix)), str(len(selected.encode("utf-16-le"))//2))
    t.note("Copied " + repr(actual) + "; expected " + repr(selected))
    t.check(actual == selected, "the original selection copies both lines")
    capture(app, "transcript-selection-before-burst")
    for i in range(7): sam.send_text(room, "Sprinkler reading " + str(i+1))
    t.wait("the last new event arrived", lambda: message_cell(app, "Sprinkler reading 7"), 12)
    t.check(copied().encode() == selected.encode(), "copy still returns the same UTF-8 bytes")
    capture(app, "transcript-selection-after-burst")


@kit.row("UX86", "A formatted offline send keeps its quote, link and list on every frame through retry and echo", unlocked=True)
def rich_retry(t):
    import threading
    from types import SimpleNamespace
    from rows_a17 import RefusingProxy, failure_line
    from rows_b30 import record

    class SendGate(RefusingProxy):
        def handle(self, request):
            if request.command == "PUT" and "/send/m.room.message/" in request.path:
                self.waiting.set()
                self.release.wait(15)
            super().handle(request)

    server = t.server()
    alice, sam = server.register("alice"), server.register("sam")
    proxy = SendGate(t, server.port, t.instance.port_base + 7)
    proxy.waiting, proxy.release = threading.Event(), threading.Event()
    app = t.launch(agent=False, extra_env={"FABRIC_SUITE_PRIVATE_PASTEBOARD": "1"})
    steps.sign_in(t, app, SimpleNamespace(url=proxy.url), alice)
    room = steps.open_room(t, app, alice, sam, "Garden notes")
    field = "role=AXTextArea;label=Message"
    subject = "Garden temperature"
    html = ('<blockquote><p>Garden temperature</p><blockquote><p>Nested observation</p></blockquote></blockquote>'
            '<ul><li><a href="https://example.org/garden">Thermometer</a></li><li>Watering schedule</li></ul>')
    editor(app, field, "paste-html", html)
    capture(app, "garden-retry-composer")
    proxy.refusing = True
    record(app, "start")
    app.press("role=AXButton;exact=Send")
    t.wait("the pending send at the interrupted connection", proxy.waiting.is_set, 10)
    capture(app, "garden-pending-send")
    proxy.release.set()
    t.wait("the failed send offers recovery", lambda: failure_line(app, subject), 12)
    capture(app, "garden-refused-send")
    proxy.waiting.clear()
    proxy.release.clear()
    proxy.refusing = False
    message_action(t, app, subject, "Try Again")
    t.wait("the retried send in flight", proxy.waiting.is_set, 10)
    capture(app, "garden-retried-send")
    proxy.release.set()
    delivered = t.wait("one acknowledged event on the server", lambda: next((e for e in sam.history(room)
                       if subject in e.get("content", {}).get("body", "")), None), 12)
    from rows_b40 import drawn_rows
    t.wait("the acknowledged message in the transcript", lambda: any(r.get("event") == delivered["event_id"] for r in drawn_rows(app)), 12)
    capture(app, "garden-acknowledged-send")
    ticks = record(app, "stop")
    samples = []
    for tick in ticks:
        for row in tick["rows"]:
            if subject in row.get("label", "") and row.get("room") == room and row.get("shown"):
                samples.append([(p["name"], p["frame"]) for p in row["parts"] if p["name"] in ("bodyLine", "quoteBar", "bodyLink")])
    t.check(bool(samples), "the frame recorder saw the sending and acknowledged message")
    signature = samples[-1]
    t.check(sum(k == "quoteBar" for k, _ in signature) >= 2 and any(k == "bodyLink" for k, _ in signature),
            "the rendered message has nested quote bars and an interactive link: " + str(signature))
    t.check(all(s == signature for s in samples), f"all {len(samples)} visible frames have the same rich line geometry")
    content = delivered["content"].get("formatted_body", "")
    t.check("<ul>" in content and content.count("<blockquote>") >= 2 and "https://example.org/garden" in content,
            "the homeserver got the same quote depth, list and link as the composer")
