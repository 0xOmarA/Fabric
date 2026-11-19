"""H18. A search result draws a member mention, a local nonmember mention and a web link."""

from __future__ import annotations

import rows_h as h
from kit import Fail, Row, row
from rows_b52 import mention_names, mention_problems, mention_room, send_mentions
from search_rows import label, results_in


@row("H18", "Search results draw both mentions and the link as the conversation does", unlocked=True)
def h18(t: Row) -> None:
    server, alice, bob, room, tag, people = mention_room(t)
    app = t.launch(agent=False)
    h.ready(t, app, server, alice)
    url = f"https://example.org/plan-{tag}"
    words = f"launchplan{tag}"
    send_mentions(bob, room, people, words, url)
    # A list preview proves both names arrived before opening the room or starting search.
    names = mention_names(tag)
    room_name = f"Mentions room {tag}"
    t.wait("the unopened room's preview to name both people", lambda: any(
        node["role"] == "AXCell" and room_name in label(node) and all(name in label(node) for name in names)
        for node in app.tree()), 45)
    h.open_results(t, app, words)

    problems = ["no search card for Bob's message appeared"]

    def named_card() -> bool:
        nonlocal problems
        tree = app.tree()
        page = results_in(tree) or {}
        table = page.get("path")
        found = next((n for n in tree if table and n["path"].startswith(table + "/") and n["role"] == "AXCell"
                      and words in label(n)), None)
        if found is None:
            return False
        row_path = found["path"].rsplit("/", 1)[0] if page.get("role") == "AXTable" else found["path"]
        links = [label(n) for n in tree if n["role"] == "AXLink" and n["path"].startswith(row_path + "/")]
        texts = [label(found)] + [label(n) for n in tree if n["path"].startswith(row_path + "/") and label(n)]
        problems = [problem for person, name in zip(people, names)
                    for problem in mention_problems(" ".join(texts), links, name, person.user_id)]
        if url not in links:
            problems.append(f"the card holds no link to {url}")
        if not problems:
            t.note(f"the card reads {texts}; its links: {links}")
        return not problems

    try:
        t.wait("Bob's result card with both named mentions and the web link", named_card, 30)
    except Fail:
        raise Fail(" | ".join(problems)) from None
