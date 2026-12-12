"""Keyboard navigation and overflow in the actual New Message recipient picker."""
import backends
import kit
import matrix
import steps

from rows_activity_inbox import capture


@kit.row("B58", "The recipient picker keeps its rows during keyboard navigation and explains its eight-match limit", unlocked=True)
def recipients(t):
    server = t.server()
    alice = server.register("alice")
    room = alice.create_room("Garden club")
    for index in range(12):
        person = server.register(f"sam{index:02d}")
        name = f"Garden {'Team Gold' if index < 7 else 'Team Silver' if index == 7 else 'Other'} {index:02d}"
        person.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(person.user_id)}/displayname", {"displayname": name})
        alice.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/invite", {"user_id": person.user_id})
        person.join(room)
    app = t.launch(agent=False, attention="idle")
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, "Garden club")
    app.menu("File/New Message")
    app.wait_for("the native To field", 15, role="AXTextField", exact="To")
    field = "role=AXTextField;exact=To"
    hint = "Showing the first 8 matches"
    for query, count in [("Garden Team Gold", 7), ("Garden Team", 8), ("Garden", 12)]:
        app.set(field, query)
        def visible():
            return [n for n in app.tree(25) if n.get("role") == "AXButton" and "Garden" in kit.name_of(n) and "@sam" in kit.name_of(n)]
        t.wait(f"{count} matches produce {min(count, 8)} visible candidates", lambda: len(visible()) == min(count, 8)
               and bool(app.find(role="AXStaticText", label=hint, quick=True)) == (count > 8), 20)
        capture(app, f"recipient-{count}-matches")
    initial = [n["path"] for n in visible()]
    app.ax("keys", field, *["down"] * 7, backend=backends.IN_APP)
    t.check([n["path"] for n in visible()] == initial, "all eight recipient rows stayed in place")
    capture(app, "recipient-eighth-highlighted")
    chosen = kit.name_of(visible()[-1]).split(",")[0]
    app.ax("keys", "id=composer", "text:Are you free on Friday?", "return", backend=backends.IN_APP)
    t.wait("the same candidates return after writing", lambda: len(visible()) == 8, 12)
    capture(app, "recipient-after-writing")
    app.ax("keys", field, "return", backend=backends.IN_APP)
    app.wait_for("the highlighted recipient became a chip", 12, role="AXPopUpButton", label=chosen)
    t.wait("the new conversation keeps the sentence", lambda: any(
        n["role"] == "AXTextArea" and n.get("value") == "Are you free on Friday?" and chosen in kit.name_of(n)
        for n in app.tree(25)), 12)
    capture(app, "recipient-chosen-by-keyboard")
