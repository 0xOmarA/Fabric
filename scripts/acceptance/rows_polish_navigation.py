"""Reading positions across a quote jump, a search landing and a responsive thread layout."""
import datetime
import json
import time
from types import SimpleNamespace

import backends
import kit
import rows_h as search
import steps
from rows_activity_inbox import capture, send
from rows_b40 import drawn_rows
from rows_d8 import Proxy
from rows_polish_conversation import editor, message_action, open_garden


def visible(app, event):
    for row in drawn_rows(app):
        if row.get("event") == event and row.get("shown") and row.get("viewport"):
            return row
    return None


def offset(row):
    _, y, _, h = row["frame"]
    _, vy, _, vh = row["viewport"]
    return vy + vh - y - h


def scroll_area(app, thread=False):
    tree = app.tree(40)
    tables = [n for n in tree if n["role"] == "AXTable" and kit.name_of(n).startswith("Messages")]
    table = tables[-1 if thread else 0]
    area = next(n for n in reversed(tree) if n["role"] == "AXScrollArea" and table["path"].startswith(n["path"] + "/"))
    return "path=" + area["path"]


@kit.row("UX71", "Back restores the pressed reply's exact reading line after an older quote is opened", unlocked=True)
def return_from_original(t):
    app, _, room, (sam,) = open_garden(t, people=("Sam",))
    app.resize(960, 570)
    original = sam.send_text(room, "Check the readings on the greenhouse wall.")
    for i in range(80): sam.send_text(room, f"Morning observations, bed {i + 1}")
    words = "Confirmed the greenhouse wall readings."
    reply = send(sam, room, {"msgtype": "m.text", "body": words, "m.relates_to": {"m.in_reply_to": {"event_id": original}}})
    for i in range(9): sam.send_text(room, f"Afternoon observations, bed {i + 1}")
    t.wait("the afternoon entries arrive", lambda: any("Afternoon observations" in kit.name_of(n) for n in app.tree(35)), 20)
    app.ax("keys", "role=AXTable;label=Messages", "cmd+down", backend=backends.IN_APP)
    area = scroll_area(app)
    def reach_reply():
        row = visible(app, reply)
        if row and 10 < offset(row) < row["viewport"][3] - row["frame"][3]: return row
        app.scroll(area, by=-90 if not row else (28 if offset(row) > 10 else -28))
    before = t.wait("the reply above the live end is completely on screen", reach_reply, 20)
    top = offset(before)
    capture(app, "reading-at-reply")
    message_action(t, app, words, "Show Original")
    t.wait("the older original actually enters view", lambda: visible(app, original), 20)
    capture(app, "reading-quoted-original")
    app.press("id=fabric.toolbar.back")
    row = t.wait("the same reply returns to its reading line", lambda: (r := visible(app, reply)) and abs(offset(r) - top) <= 1 and r, 20)
    t.note(f"Reply {reply} started {top} pt below the viewport top and returned at {offset(row)} pt")
    capture(app, "reading-back-at-reply")


@kit.row("UX87", "Widening and narrowing a long thread retains the same reply and keyboard responder", unlocked=True)
def compact_thread(t):
    from rows_b6 import reply_in_thread
    from rows_b43 import in_thread
    app, _, room, (sam,) = open_garden(t, people=("Sam",))
    root = sam.send_text(room, "Propagation journal")
    replies = [send(sam, room, in_thread(root, f"Bench reading {i + 1:02} at noon")) for i in range(64)]
    app.resize(472, 640)
    reply_in_thread(t, app, "Propagation journal")
    t.wait("the complete thread opens", lambda: visible(app, replies[-1]), 25)
    field = "role=AXTextArea;label=Reply"
    app.ax("keys", field, "text:Review the records", backend=backends.IN_APP)
    area = scroll_area(app, thread=True)
    def midway():
        for row in drawn_rows(app):
            if row.get("event") in replies[24:40] and row.get("shown") and 30 < offset(row) < 200:
                return row
        app.scroll(area, by=-4, times=2)
    mid = t.wait("a middle reply in the thread", midway, 30)
    anchor, baseline = mid["event"], offset(mid)
    for index, width in enumerate((472, 1180, 472)):
        app.resize(width, 640)
        time.sleep(0.5)
        row = visible(app, anchor)
        capture(app, "reading-thread-" + str(width) + ("-return" if index == 2 else ""))
        t.check(row is not None and abs(offset(row) - baseline) <= 1, f"at {width} pt {anchor} stays at {baseline} pt, observed {offset(row) if row else 'off screen'}")
        state = editor(app, field, "state")
        t.check(state["focused"] and state["text"] == "Review the records", "the thread composer still has the keyboard and its unsent draft")


@kit.row("UX64", "Search shows the first matching line at the start of history and beside a day boundary", unlocked=True)
def search_landings(t):
    import search_switch
    class DatedEvents(Proxy):
        def rewrite(self, method, bare, data):
            data = super().rewrite(method, bare, data)
            if not data.startswith((b"{", b"[")): return data
            root = json.loads(data)
            def date_events(value):
                if isinstance(value, list):
                    for child in value: date_events(child)
                elif isinstance(value, dict):
                    body = (value.get("content") or {}).get("body", "") if isinstance(value.get("content"), dict) else ""
                    if " from the orchard beds, entry " in str(body) and value.get("event_id"):
                        value["origin_server_ts"] = yesterday + (int(body.rsplit(" ", 1)[1]) - 1) * 15000
                    for child in value.values(): date_events(child)
            date_events(root)
            return json.dumps(root, separators=(",", ":")).encode()
    server = t.server()
    alice, sam = server.register("alice"), server.register("sam")
    room = sam.create_room("Orchard log", invite=[alice.user_id])
    alice.join(room)
    hits, dates = [], {}
    yesterday = int((datetime.datetime.now().astimezone().replace(hour=23, minute=56, second=0) - datetime.timedelta(days=1)).timestamp() * 1000)
    proxy = DatedEvents(t, server.port, t.instance.port_base + 7)
    app = t.launch(agent=False)
    steps.sign_in(t, app, SimpleNamespace(url=proxy.url), alice)
    app.resize(960, 480)
    steps.wait_listed(t, app, "Orchard log")
    app.select("role=AXCell;label=Orchard log")
    for i in range(30):
        word = {0: "seedinventory", 16: "morningreview"}.get(i)
        event = sam.send_text(room, f"{word or 'Observations'} from the orchard beds, entry {i+1}")
        dates[event] = yesterday + i * 15000
        if word: hits.append((word, event))
    t.wait("the latest orchard entry reaches Fabric", lambda: any("entry 30" in kit.name_of(n) for n in app.tree(40)), 20)
    for word, event in hits:
        search_switch.wait_until_the_file_answers(t, app, word)
        search.open_results(t, app, word)
        search.hits(t, app, word, 25)
        app.menu("Edit/Find/Find Next")
        row = t.wait("the source row at " + word, lambda: visible(app, event), 20)
        capture(app, "short-search-" + word)
        top = offset(row)
        t.check(top >= 0 and top + min(row["frame"][3], 45) <= row["viewport"][3], f"the name and match are fully inside the reading viewport at {top} pt")
        app.press("id=fabric.toolbar.back")


@kit.row("UX74", "Slow diagonal approaches to both ends of a message toolbar keep its actions available", unlocked=True)
def diagonal_actions(t):
    from rows_polish_conversation import message_cell
    app, _, room, (sam,) = open_garden(t, people=("Sam",))
    app.resize(960, 680)
    for words in ("Morning inspection", "Greenhouse photos are ready.", "Afternoon inspection"):
        sam.send_text(room, words)
    subject = "Greenhouse photos are ready."
    cell = t.wait("the target row", lambda: message_cell(app, subject), 15)
    window = next(n for n in app.tree() if n["role"] == "AXWindow")
    ox, oy, _, _ = window["frame"]
    first = True
    for side in ("first", "last"):
        cell = message_cell(app, subject)
        cx, cy, cw, ch = cell["frame"]
        start = (cx + cw * .63, cy + ch * .72)
        def at(pos):
            answer = app.ax("first-click", "role=AXWindow", f"{pos[0]-ox},{pos[1]-oy}", "tracking-move", backend=backends.IN_APP)
            return json.loads(answer.stdout)
        at_start = at(start)
        t.note("Tracking the native row at " + str(at_start))
        t.check(at_start["scale"] == 2, "the native app window uses two backing pixels per point")
        capture(app, "diagonal-hover-start")
        def active(pos):
            return sorted(at(pos)["buttons"], key=lambda button:button["frame"][0])
        actions = t.wait("the row's native message actions appear under the pointer", lambda: active(start), 8)
        button = actions[0 if side == "first" else -1]
        bx, by, bw, bh = button["frame"]
        end = (ox + bx + bw/2, oy + by + bh/2)
        for step in range(1, 13):
            fraction = step/12
            pos = tuple(a+(b-a)*fraction for a,b in zip(start,end))
            shown = active(pos)
            time.sleep(.11)
            t.check(bool(shown) and shown[0]["frame"] == actions[0]["frame"], f"{side} end, step {step}: the toolbar still belongs to the same message")
        capture(app, "diagonal-action-" + side)
        if first:
            app.ax("first-click", "role=AXWindow", f"{end[0]-ox},{end[1]-oy}", "tracking-click", backend=backends.IN_APP)
            first = False
            t.wait("the reaction lands on that message", lambda: any(e.get("type")=="m.reaction" for e in sam.messages(room, 20)), 8)
        else:
            app.ax("watch-menu", "Reply", "message-menu", backend=backends.IN_APP)
            app.ax("first-click", "role=AXWindow", f"{end[0]-ox},{end[1]-oy}", "tracking-click", backend=backends.IN_APP)
            t.wait("More opens the message menu", lambda: "Reply" in app.ax("pressed-menu", check=False, backend=backends.IN_APP).stdout, 5)


@kit.row("UX97", "A room removed under its details sheet returns keyboard navigation to the rooms list", unlocked=True)
def remove_while_reading_details(t):
    import matrix
    server = t.server()
    alice, sam = server.register("alice"), server.register("sam")
    names = ("Apples", "Blueberries", "Currants", "Damsons")
    rooms = [sam.create_room(name, invite=[alice.user_id]) for name in names]
    from rows_b16_b17 import put_tag, delete_tag
    for index, room in enumerate(rooms):
        alice.join(room)
        put_tag(alice, room, "m.favourite", {"order": (index+1)/5})
    app = t.launch(agent=False, attention="attended")
    steps.sign_in(t, app, server, alice)
    for name in names: steps.wait_listed(t, app, name)
    row = "role=AXCell;label=Blueberries"
    app.select(row)
    title = t.wait("Blueberries is in the conversation header", lambda: steps.header_title(app.tree(), "Blueberries"), 15)
    app.ax("keys", "role=AXTable;label=Rooms", "focus-only", backend=backends.IN_APP)
    app.press("path=" + title["path"])
    app.wait_for("room details", 15, exact="About")
    capture(app, "room-before-removal")
    delete_tag(alice, rooms[1], "m.favourite")
    t.wait("the remote update removed the source from Favourites", lambda: "m.favourite" not in alice.call("GET", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/rooms/{matrix.quote(rooms[1])}/tags").get("tags", {}), 15)
    time.sleep(.6)
    close = app.find(role="AXButton", exact="Close")
    if close: app.press("path=" + close["path"])
    def moved_out():
        cells = [kit.name_of(n) for n in app.tree(38) if n["role"] == "AXCell"]
        before = next((i for i, label in enumerate(cells) if "Blueberries" in label), None)
        last_favourite = next((i for i, label in enumerate(cells) if "Damsons" in label), None)
        return last_favourite is not None and (before is None or before > last_favourite)
    t.wait("the old row no longer exists between Apples and Currants", moved_out, 15)
    state = json.loads(app.ax("keys", "role=AXWindow", "focus-state", backend=backends.IN_APP).stdout)
    t.check("Table" in state["type"], "the owning rooms list receives the keyboard: " + str(state))
    app.ax("keys", "role=AXWindow", "down", "return", backend=backends.IN_APP)
    destination = t.wait("the next arrow and Return open a surviving room", lambda: next((name for name in names if name!=names[1] and steps.header_title(app.tree(), name)), None), 15)
    t.note("Opened by keyboard after dismissal: " + destination)
    time.sleep(.6)
    capture(app, "room-after-removal")


@kit.row("UX89", "Newly indexed older messages retain the expanded result and its reading position", unlocked=True)
def revised_search_order(t):
    from rows_polish_media import MediaGate
    from rows_h19 import choose_sort
    server = t.server()
    alice, sam = server.register("alice"), server.register("sam")
    room = sam.create_room("Garden journals", invite=[alice.user_id])
    alice.join(room)
    proxy = MediaGate(t, server)
    app = t.launch(agent=False)
    steps.sign_in(t, app, SimpleNamespace(url=proxy.url), alice)
    steps.wait_listed(t, app, "Garden journals")
    app.select("role=AXCell;label=Garden journals")
    app.resize(1320, 710)
    term = "horticulture"
    subject = "Horticulture observations from the north garden"
    for i in range(5): sam.send_text(room, f"Daily horticulture reading {i+1}")
    target = sam.send_text(room, subject + "\n" + "\n".join(f"Bench {i+1}: record the leaves and root samples after watering." for i in range(11)))
    for i in range(7): sam.send_text(room, f"Weekly horticulture summary {i+1}")
    import search_switch
    search_switch.wait_until_the_file_answers(t, app, term, limit=30)
    search.open_results(t, app, term)
    search.hits(t, app, "Weekly", 20)
    t.check(choose_sort(t, app, "Oldest"), "the oldest-first order is selected")
    def result():
        return next((r for r in (search.results(app) or []) if subject in search.labels(r)), None)
    chosen = t.wait("the journal in the ordered results", result, 15)
    app.press("path="+chosen["path"])
    capture(app, "ranked-chosen-before")
    collapsed = result()["frame"][3]
    row = result()
    more = next(n for n in app.tree(38) if n["path"].startswith(row["path"] + "/") and n["role"] == "AXButton" and kit.name_of(n) == "Show full message")
    app.press("path=" + more["path"])
    app.ax("keys", "view-id=fabric.part.search-results-list", "focus-only", backend=backends.IN_APP)
    t.wait("the chosen hit grows to show every line", lambda: result()["frame"][3] > collapsed, 12)
    time.sleep(.4)
    before = result()
    y, height = before["frame"][1], before["frame"][3]
    capture(app,"ranked-expanded-before")
    for i in range(3): sam.send_text(room, f"Archived bed {i+1}: horticulture from the previous season")
    def revised():
        labels = [search.labels(r) for r in (search.results(app) or [])]
        first_archive = next((i for i,r in enumerate(labels) if "Archived bed" in r),None)
        selected = next((i for i,r in enumerate(labels) if subject in r),None)
        return first_archive is not None and selected is not None and first_archive < selected
    try:
        t.wait("older messages are indexed and move above the selected hit", revised, 18)
    except kit.Fail:
        capture(app, "ranked-after-arrival")
        t.note("Current ordering: " + str([search.labels(row)[:180] for row in (search.results(app) or [])]))
        raise
    time.sleep(.4)
    after = result()
    capture(app,"ranked-expanded-after")
    t.check(abs(y-after["frame"][1])<=1 and abs(height-after["frame"][3])<=1, f"expanded height {height} and screen position {y} survive re-ranking: {after['frame']}")
    app.ax("keys", "role=AXWindow", "return", backend=backends.IN_APP)
    t.wait("Return opens the same Matrix event in the main conversation", lambda: visible(app,target) and search.results(app) is None, 15)
    capture(app,"ranked-selected-event")
