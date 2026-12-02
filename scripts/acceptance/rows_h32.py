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
        items = coverage.choose_conversation(t, app, note, order[index])
        t.check([name for name in items if name in order] == order, f"room order on opening {index + 1}: {items}")
        steps.wait_open(t, app, "Design", 20)
        bob.send_text(room, f"Sync boundary {index}")
