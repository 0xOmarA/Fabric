"""Coverage keeps twenty waiting rooms in a stable order and distinguishes duplicate names."""
import rows_h as search
import rows_h24 as coverage
import search_switch
import steps
from kit import Row, row


@row("H32", "Twenty incomplete rooms retain a predictable order and each duplicated name shows its address")
def h32(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    names = ["Design", "Design"] + [f"Project {i}" for i in range(18, 0, -1)]
    expected = []
    host = search.NioHost(t)
    try:
        peer = host.peer(bob)
        for name in names:
            room = host.call(peer, "create_room", {"name": name, "invite": [alice.user_id], "encrypted": True})["room_id"]
            alice.join(room)
            host.call(peer, "sync_once", {"timeout_ms": 0})
            host.call(peer, "send_text", {"room": room, "body": "Survey worksheet"})
            expected.append(f"{name} · {room}" if name == "Design" else name)
    finally:
        host.close()
    room = bob.create_room("Survey report", invite=[alice.user_id])
    alice.join(room)
    bob.send_text(room, "fieldcoverage report")
    app = t.launch(agent=False)
    search.ready(t, app, server, alice)
    steps.wait_listed(t, app, "Project 18")
    order = sorted(expected[:2]) + list(reversed(expected[2:]))
    for index in range(2):
        search_switch.wait_until_the_file_answers(t, app, "fieldcoverage")
        search.hits(t, app, "fieldcoverage report", 30)
        note = app.wait_for("coverage link", 20, role="AXStaticText", label=coverage.LINK)
        if index == 0:
            app.in_app_picture("room-coverage", "search results with twenty rooms missing keys")
        items = coverage.choose_conversation(t, app, note, order[index], "coverage-menu-" + str(index + 1))
        t.check([name for name in items if name in order] == order, f"room order on opening {index + 1}: {items}")
        steps.wait_open(t, app, "Design", 20)
        bob.send_text(room, f"Sync boundary {index}")


@row("UX23", "Localized missing-message counts agree between search coverage and each room's menu detail", unlocked=True)
def coverage_count_formats(t: Row) -> None:
    from rows_activity_inbox import capture, fixture_database
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Greenhouse records", invite=[alice.user_id])
    alice.join(room)
    bob.send_text(room, "fieldcoverage summary")
    app = t.launch(agent=False)
    search.ready(t, app, server, alice)
    search_switch.wait_until_the_file_answers(t, app, "fieldcoverage")
    app.quit()
    for locale, separator in (("en_US", ","), ("de_DE", ".")):
        for count in (999, 1000, 10000):
            app = t.launch(agent=False, arguments=["-AppleLocale", locale, "-AppleLanguages", "(en)"])
            search_switch.wait_until_the_file_answers(t, app, "fieldcoverage")
            with fixture_database(t, "store.sqlite") as db:
                changed = db.execute("update search_coverage set undecryptable=?,reaches_start=2 where room_nid=(select room_nid from room_ref where room_id=?)", (count, room))
                t.check(changed.rowcount == 1, "the focused fixture sets the live room's materialized coverage total")
            search.open_results(t, app, "summary")
            search.hits(t, app, "fieldcoverage summary", 20)
            formatted = format(count, ",").replace(",", separator)
            node = app.wait_for("the grouped incomplete count", 20, role="AXStaticText", label=formatted)
            t.check(formatted in search.labels(node), "the note names " + formatted + " waiting messages")
            capture(app, f"coverage-{locale[:2]}-{count}")
            note = app.wait_for("the coverage disclosure", 15, role="AXStaticText", label=coverage.LINK)
            coverage.choose_conversation(t, app, note, "Greenhouse records", f"coverage-menu-{locale[:2]}-{count}")
            app.quit()


@row("UX14", "Global search disambiguates two unnamed federated rooms on the suggestion itself", unlocked=True)
def unnamed_federated(t: Row) -> None:
    import json
    from rows_activity_inbox import capture, fixture_database
    server = t.server()
    alice = server.register("alice")
    ids = []
    for name in ("Glasshouse east", "Glasshouse west"):
        ids.append(alice.create_room(name))
    app = t.launch(agent=False)
    search.ready(t, app, server, alice)
    steps.wait_listed(t, app, "Glasshouse west")
    search_switch.wait_until_the_file_answers(t, app, "glasshouse")
    expected = ["!glasshouse:orchard.example", "!glasshouse:nursery.example"]
    with fixture_database(t, "store.sqlite") as db:
        for real, address in zip(ids, expected):
            nid = db.execute("select room_nid from room_ref where room_id=?", (real,)).fetchone()[0]
            db.execute("update room_ref set room_id=? where room_nid=?", (address, nid))
            db.execute("update room_summary set display_name=?,name_source=6 where room_nid=?", (json.dumps({"roomId": address}).encode(), nid))
            for table in ("room_directory_word", "room_directory_tri"):
                db.execute("update " + table + " set name=? where rowid=?", (address, nid))
    search.type_query(t, app, "glasshouse")
    def choices():
        rows = search.suggestion_rows(app)
        return [r for r in rows if "Unnamed conversation" in search.labels(r)]
    t.note("Room suggestions: " + str([search.labels(r) for r in search.suggestion_rows(app)]))
    result = t.wait("two distinct unnamed-room suggestions", lambda: (r := choices()) and len(r) == 2 and r, 15)
    t.check(all(any(address in search.labels(r) for r in result) for address in expected), "each row gives its own complete federated address")
    capture(app, "two-unnamed-federated-rooms")
    app.press(search.named_selector(next(r for r in result if expected[1] in search.labels(r))))
    t.wait("the picker closed after choosing the second address", lambda: not search.suggestion_rows(app), 10)
