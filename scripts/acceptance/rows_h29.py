"""Keyboard selection follows the same search match when the directory adds a better match above it."""
import rows_h as search
import steps
from kit import Row, row
from rows_h24k import keys
from search_rows import label


@row("H29", "A late conversation match preserves the keyboard's chosen room")
def h29(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    later = ["Quartz directory match A", "Quartz directory match B"]
    recent = ["Evening Quartz", "Morning Quartz"]
    landing = "Search starting room"
    for name in [landing, *later, *recent]:
        alice.join(bob.create_room(name, invite=[alice.user_id]))
    app = t.launch(agent=False)
    search.ready(t, app, server, alice)
    for name in [*recent, landing]:
        app.wait_for(name, 30, role="AXCell", label=name)
        app.select(f"role=AXCell;label={name}")
        steps.wait_open(t, app, name, 20)
    app.ax("focus", search.SEARCH_FIELD)

    def rows_by_position():
        return sorted(search.suggestion_rows(app), key=lambda item: item["frame"][1])

    def recent_matches():
        names = [label(item) for item in rows_by_position() if label(item) in recent]
        return names if len(names) == 2 else []

    initial = t.wait("both recent rooms in the empty search field", recent_matches, 15)
    chosen = initial[1]
    # The same event turn shows the two recent matches, then chooses the second before the directory answers.
    keys(app, search.SEARCH_FIELD, "text:Quartz", "down", "down", "down")
    matches = t.wait("the new first match from the directory", lambda: [
        label(item) for item in rows_by_position() if label(item) in [*later, *recent]
    ] if app.find(role="AXRow", label=later[1]) else [], 20)
    t.check(matches[:2] == later and matches.index(chosen) >= 2, f"directory matches {matches}; chosen {chosen}")
    app.in_app_picture("selected-match", "the selected search suggestion after its row moved")
    keys(app, search.SEARCH_FIELD, "return")
    steps.wait_open(t, app, chosen, 10)
    t.note(f"Return opened {chosen}")
