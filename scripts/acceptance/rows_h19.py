"""H19. Search results can be sorted by Most relevant, Newest and Oldest (the owner's report, 2026-11-18 evening). On
develop 7edf042769 (18:23) the results offer no sort at all."""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List, Optional

import kit
import matrix
import rows_h as h
import steps
from kit import Fail, Row, row
from search_rows import RESULTS, SORTS, label, message_cards, plain, results_table, setup

def sort_controls(tree: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """The results page's elements that name a way to sort (Most relevant, Newest, Oldest, or Sort)."""
    return [n for n in tree if n["role"] in ("AXPopUpButton", "AXMenuButton", "AXButton", "AXRadioButton", "AXMenuItem")
            and (any(s in label(n) for s in SORTS) or label(n).startswith("Sort"))]


@row("H19", "Search results can be sorted by Most relevant, Newest and Oldest", unlocked=True)
def h19(t: Row) -> None:
    """Three messages holding one word, sent in order a minute's seconds apart. The results page must offer the three
    sorts; Newest must list them newest first and Oldest oldest first. On develop 7edf042769 the page offers no sort at
    all (only the scope, Everywhere or In the conversation, and the kinds, All, Messages, Conversations, Files)."""
    app, alice, bob, room, tag, _ = setup(t)
    word = f"sortword{tag}"
    sent = []
    for n in ("first", "second", "third"):
        sent.append(f"the {n} {word}")
        bob.send_text(room, sent[-1])
        time.sleep(1.2)
    steps.wait_shows_anywhere(t, app, sent[-1], 30)
    h.open_results(t, app, word)
    t.wait("the three messages in the results", lambda: len(message_cards(app.tree(), sent)) == 3, 30)
    controls = sort_controls(app.tree())
    t.note(f"the results list them {message_cards(app.tree(), sent)}; sort controls: {[(n['role'], label(n)) for n in controls]}")
    if not controls:
        raise Fail("the search results offer no way to sort (no Most relevant, Newest or Oldest)")
    problems = []
    for choice, order in (("Newest", list(reversed(sent))), ("Oldest", sent)):
        chosen = choose_sort(t, app, choice)
        if not chosen:
            problems.append(f"the results offer no “{choice}” to choose")
            continue
        try:
            t.wait(f"the results in {choice} order", lambda: message_cards(app.tree(), sent) == order, 10)
            t.note(f"{choice}: {message_cards(app.tree(), sent)}")
        except Fail:
            problems.append(f"{choice} lists {message_cards(app.tree(), sent)}, not {order}")
    if problems:
        raise Fail(" | ".join(problems))


def choose_sort(t: Row, app: kit.App, choice: str) -> bool:
    """Chooses the sort `choice`: a button or radio named with it pressed, else an item of the menu of the control that
    names the sort, through the in-app menu steps."""
    def control() -> Optional[Dict[str, Any]]:
        controls = sort_controls(app.tree())
        direct = next((n for n in controls if n["role"] in ("AXButton", "AXRadioButton") and kit.named(n, choice)), None)
        return direct or next((n for n in controls if n["role"] in ("AXPopUpButton", "AXMenuButton")), None)

    try:
        target = t.wait(f"the control for {choice} sort", control, 10)
    except Fail:
        return False
    query = h.named_selector(target)
    if target["role"] in ("AXButton", "AXRadioButton"):
        app.press(query)
        return True
    try:
        app.in_app_menu(query, choice, "the sort menu")
    except Fail:
        app.in_app_built_menu(query, choice, "the sort menu")
    return True


