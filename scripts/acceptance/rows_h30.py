"""The search page exposes the matching excerpt, one-card expansion and context-specific recovery."""
import kit
import rows_h as search
import search_switch
from kit import Row, row


@row("H30", "Search explains its sort, shows a late match and expands only the chosen message")
def h30(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Field notes", invite=[alice.user_id])
    alice.join(room)
    word = "moonstone"
    for section in ["Meadow", "Orchard", "River"]:
        paragraphs = [f"{section} observation {i}. The survey continued across the north field." for i in range(1, 9)]
        paragraphs[4] = f"The {word} was found beside the {section.lower()}."
        bob.send_text(room, "\n\n".join(paragraphs))
    app = t.launch(agent=False)
    search.ready(t, app, server, alice)
    search_switch.wait_until_the_file_answers(t, app, word)

    def cards():
        items = search.results(app) or []
        return sorted(items, key=lambda item: item["frame"][1]) if len(items) == 3 else []

    app.resize(472, 800)
    t.wait("all three excerpts", cards, 30)
    sort = app.wait_for("the selected sort", 15, label="Sorted by")
    t.check(sort.get("value") == "Most relevant", f"closed sort value {sort.get('value')!r}")
    app.in_app_picture("compact-search-sort", "the closed sort and fifth-paragraph matches at minimum width")
    menu = app.in_app_built_menu(search.named_selector(sort), "Oldest", "result sort")
    titles = [title.translate(kit.NAME_MARKS) for title in menu["items"]]
    t.check("Most relevant (default)" in titles and "Oldest" in titles, f"sort choices {titles}")
    app.wait_for("Oldest as the selected sort", 10, role=sort["role"], label="Oldest")
    app.resize(1024, 900)
    rows = t.wait("three resolved matches", cards, 10)
    heights = [item["frame"][3] for item in rows]
    tree = app.tree()
    buttons = [node for node in tree if kit.named(node, "Show full message")]
    buttons.sort(key=lambda node: node["frame"][1])
    t.check(len(buttons) == 3, f"the page offers one expansion for each of its {len(rows)} messages")
    app.in_app_picture("three-folded", "three messages folded around the word in their fifth paragraph")
    app.press(f"path={buttons[1]['path']}")
    t.wait("only the middle message to grow", lambda: (
        len(current := cards()) == 3 and current[1]["frame"][3] > heights[1]
        and [current[0]["frame"][3], current[2]["frame"][3]] == [heights[0], heights[2]]), 10)
    app.in_app_picture("second-expanded", "the full middle message with the other two still folded")


@row("H31", "A search miss suggests the next edit for its active query")
def h31(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    app = t.launch(agent=False)
    search.ready(t, app, server, alice)
    for i, (query, expected) in enumerate([
        ("plutoniumtulip", "You may want to try using different keywords, checking for typos, or adjusting filters."),
        ("plutoniumtulip has:link is:thread after:2020-01-01", "Try a wider date range."),
    ]):
        search.open_results(t, app, query)
        app.wait_for(expected, 20, role="AXStaticText", label=expected)
        app.in_app_picture(f"empty-{i}", "the next suggested edit for an empty search")
