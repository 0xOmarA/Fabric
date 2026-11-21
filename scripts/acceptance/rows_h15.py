"""H15. The results say when spelling was corrected and let the person search as typed."""

import kit
import rows_h as h
import search_switch
import steps
from kit import Row, row
from search_rows import label


def result_parts(app: kit.App, role: str) -> list:
    """Reads elements of the requested role under the current results page."""
    tree = app.tree()
    return h.under(tree, h.results_page(tree), role)


@row("H15", "A misspelt search finds the intended word and says what was searched", unlocked=True)
def h15(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room_name = "Spelling checks"
    room = bob.create_room(room_name, invite=[alice.user_id])
    alice.join(room)
    corrected = "the search telescope opens tonight"
    rare = "the buget worksheet is in the appendix"
    for number in range(10):
        bob.send_text(room, f"the budget worksheet number {number} is ready")
    bob.send_text(room, corrected)
    bob.send_text(room, rare)

    app = t.launch(agent=False)
    h.ready(t, app, server, alice)
    app.wait_for("the spelling conversation", 60, role="AXCell", label=room_name)
    app.select(f"role=AXCell;label={room_name}")
    steps.wait_open(t, app, room_name, 30)
    search_switch.wait_until_the_file_answers(t, app, "search")
    h.hits(t, app, corrected, 30)

    h.open_results(t, app, "seach")
    h.hits(t, app, corrected, 30)
    t.wait("the line saying “Showing results for search instead of seach.”", lambda: any(
        label(item) == "Showing results for search instead of seach." for item in result_parts(app, "AXStaticText")
    ), 15)
    undo = t.wait("the Search for “seach” instead link on the results page", lambda: next(
        (item for item in result_parts(app, "AXLink") if label(item) == "Search for “seach” instead"), None
    ), 15)
    app.press(h.named_selector(undo))
    t.wait("Nothing turned up after choosing to search for seach as typed", lambda: any(
        label(item) == "Nothing turned up" for item in result_parts(app, "AXStaticText")
    ), 15)
    t.check(not result_parts(app, "AXLink") and h.results(app) == [],
            "searching for seach as typed shows no hits and offers no correction again")

    h.open_results(t, app, "buget")
    h.hits(t, app, rare, 30)
    t.wait("Did you mean budget while the typed match is shown", lambda: any(
        label(item) == "Did you mean budget?" for item in result_parts(app, "AXLink")
    ), 15)
    hits = h.results(app) or []
    t.check(len(hits) == 1 and rare in h.labels(hits[0]),
            "the submitted spelling buget keeps its own match and offers budget separately")
