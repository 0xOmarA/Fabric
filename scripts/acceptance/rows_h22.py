"""H22. Edit › Find › Find Next and Find Previous, chosen from the menu bar, step the search results page whatever text has
the focus (search-page-find-by-menu; DESIGN.md S20, O11: chosen with the mouse as ⌘G steps them from the keyboard).

bob writes one message holding a word in each of three conversations with alice. alice searches the word; the results
page lists the three, one card a conversation. With the keyboard in the toolbar's search field, where the search left
it (the page has no message box: it takes the conversation's place), the row chooses Edit › Find › Find Next and
Find Previous through Accessibility (the menu stays closed and the copy stays in the background).
The judgement, after each choice:

1. the choice is taken (an item that is not enabled refuses the press, and the row fails with the driver's words);
2. exactly one card reads selected (AXSelected, read with `axdrive audit`), in turn the page's first, second, first,
   last and first card, including the wrap in each direction;
3. that card's conversation is shown beside the results: its message in a transcript outside the page.

Then, with the results page closed, Find Next shows no result: the window stays on the conversation it shows.

On a copy that is never in front the step once went to the search field's editor and stepped nothing, with the item
enabled and no card selectable for Accessibility (search-page-chosen-spoken fixes both).
"""

from __future__ import annotations

import json
import secrets
from typing import Any, Dict, List

import kit
import rows_a10_b20 as b20
import rows_b8 as reading
import rows_h as h
import steps
from kit import Fail, Row, row
from search_rows import label, results_in

BOX = "role=AXTextArea;label=Message"


def shown_beside(tree: List[Dict[str, Any]], said: Dict[str, str]) -> List[str]:
    """The conversations whose message `said` names (room name → its words) the window shows outside the results page,
    in a transcript ("Messages")."""
    page = (results_in(tree) or {}).get("path")
    tables = [n["path"] for n in tree if n["role"] == "AXTable" and "Messages" in (label(n) or "")
              and not (page and n["path"].startswith(page + "/"))]
    found = []
    for room, words in said.items():
        if any(any(n["path"].startswith(t + "/") and words in label(n) for t in tables) for n in tree):
            found.append(room)
    return found


def card_rooms(tree: List[Dict[str, Any]], said: Dict[str, str]) -> List[str]:
    """The rooms of the results page's cards, in the page's order (a message card's label starts with its room)."""
    rows = h.result_rows(tree, results_in(tree)) if results_in(tree) else []
    order = []
    for node in rows:
        text = node.get("description") or ""
        room = next((r for r, words in said.items() if words in text), None)
        if room and room not in order:
            order.append(room)
    return order


def selected_cards(app: kit.App, said: Dict[str, str]) -> List[str]:
    """The rooms of the cards that read selected, from one `axdrive audit` read (the elements' AXSelected), the menu bar
    left out (the system's Apple menu lists the person's recent items, which no evidence may carry)."""
    result = app.ax("audit", "60", check=False)
    if result.returncode != 0:
        raise Fail(f"axdrive audit: {result.stderr.strip()}")
    nodes = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
    menus = [n["path"] + "/" for n in nodes if n["role"] == "AXMenuBar"]
    cells = [n for n in nodes if n["role"] == "AXCell" and n.get("selected") and not any(n["path"].startswith(m) for m in menus)]
    return [room for room, words in said.items() if any(words in label(n) for n in cells)]


@row("H22", "Edit › Find › Find Next and Find Previous step the search results from the menu bar", unlocked=True)
def h22(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    word = f"findstep{tag}"
    said: Dict[str, str] = {}
    rooms: Dict[str, str] = {}
    for n in (1, 2, 3):
        name = f"Step room {n} {tag}"
        room = bob.create_room(name, invite=[alice.user_id])
        rooms[name] = room
        alice.join(room)
        said[name] = f"the {word} in room {n}"
        bob.send_text(room, said[name])
    app = t.launch(agent=False)
    h.ready(t, app, server, alice)
    first_room = next(iter(said))
    app.wait_for(f"the conversation list to hold “{first_room}”", 60, role="AXCell", label=first_room)
    app.select(f"role=AXCell;label={first_room}")
    steps.wait_open(t, app, first_room, 30)
    steps.wait_transcript_shows(t, app, first_room, said[first_room], 30)
    h.open_results(t, app, word)
    order = t.wait("the results page to list the three conversations' messages",
                   lambda: (lambda o: o if len(o) == 3 else None)(card_rooms(app.tree(), said)), 30)
    t.note(f"the results page lists, in order: {order}")
    previews = {room: reading.RoomView(alice, room) for name, room in rooms.items() if name != first_room}

    def reading_state() -> Dict[str, Any]:
        return {room: (view.receipts_of(alice.user_id), reading.fully_read(alice, room)) for room, view in previews.items()}

    before_reading = reading_state()
    problems: List[str] = []
    menu = "Edit/Find/{}"
    choices = (("Find Next", order[0]), ("Find Next", order[1]), ("Find Previous", order[0]),
               ("Find Previous", order[-1]), ("Find Next", order[0]))
    for step, (item, wanted) in enumerate(choices, 1):
        try:
            b20.act(app, "menu", menu.format(item))
        except Fail as failure:
            problems.append(f"choice {step}, {item}: not taken ({failure})")
            break
        try:
            chosen = t.wait(f"choice {step}, {item}: the card of “{wanted}” selected",
                            lambda: (lambda c: c if c == [wanted] else None)(selected_cards(app, said)), 10)
            t.note(f"choice {step}, {item}: the selected card is {chosen}")
        except Fail:
            problems.append(f"choice {step}, {item}: the selected card(s) {selected_cards(app, said) or 'none'}, not "
                            f"“{wanted}” (the page's order {order})")
        try:
            beside = t.wait(f"choice {step}, {item}: the message of “{wanted}” shown beside the results",
                            lambda: (lambda b: b if b == [wanted] else None)(shown_beside(app.tree(), said)), 10)
            t.note(f"choice {step}, {item}: the window shows {beside} beside the results")
        except Fail:
            problems.append(f"choice {step}, {item}: the window shows {shown_beside(app.tree(), said) or 'no result'} beside "
                            f"the results, not “{wanted}” (the page's order {order})")
    if reading_state() != before_reading:
        problems.append("stepping changed a previewed room's server receipt or read marker")
    else:
        t.note("stepping left both previewed rooms' server receipts and read markers as they were")
    # The page closed: Find Next is the box's own again and steps no result.
    for _ in range(4):
        if h.results(app) is None:
            break
        app.press("role=AXButton;id=fabric.toolbar.back")
        try:
            t.wait("the results page to give way after Back", lambda: h.results(app) is None, 5)
        except Fail:
            continue
    if h.results(app) is not None:
        problems.append("four presses of the toolbar's Back left the results page open")
    else:
        before = steps.conversation(app)
        app.ax("focus", BOX, check=False)
        result = app.ax("menu", menu.format("Find Next"), check=False)
        after = steps.conversation(app)
        t.note(f"with the page closed, Find Next answered {result.returncode} ({(result.stderr or '').strip()[:120]}); the "
               f"window shows {after.describe()}")
        if before.name != after.name:
            problems.append(f"with the results page closed, Find Next moved the window from “{before.name}” to “{after.name}”")
    if problems:
        raise Fail(" | ".join(problems))
