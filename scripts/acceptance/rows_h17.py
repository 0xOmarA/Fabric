"""H17. From the search results, Home, DMs and Mentions leave search, and Back returns to the results (the owner's report,
2026-11-18 evening). On develop 7edf042769 (18:23) each of the three leaves the results showing."""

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

@row("H17", "From the search results Home, DMs and Mentions leave search, and Back returns to the results", unlocked=True)
def h17(t: Row) -> None:
    """Search for a word, then press each of the rail's Home, DMs and Mentions through Accessibility: the results go and
    that view shows; Back (the window's toolbar) then brings the same results back."""
    app, alice, bob, room, tag, _ = setup(t)
    words = f"plan{tag}"
    bob.send_text(room, f"the {words} for the launch")
    problems: List[str] = []
    for tab in ("Home", "DMs", "Mentions"):
        h.open_results(t, app, words)
        t.wait(f"the results for “{words}”", lambda: message_cards(app.tree(), [words]), 30)
        radio = t.wait(f"the rail's {tab}", lambda: next((n for n in app.tree() if n["role"] == "AXRadioButton"
                                                          and label(n).split(" | ")[0].split(",")[0] == tab), None), 10)
        app.press(h.named_selector(radio))
        try:
            t.wait(f"the results to go after {tab} was pressed", lambda: results_table(app) is None, 10)
            t.note(f"{tab} pressed from the results: the results went")
        except Fail:
            problems.append(f"{tab} pressed from the search results left the results showing (search did not end)")
            continue
        try:
            app.wait_for("the toolbar's Back", 10, role="AXButton", exact="Back")
        except Fail:
            problems.append(f"after {tab} from the results the window offers no Back")
            continue
        app.press("role=AXButton;exact=Back")
        try:
            t.wait(f"Back after {tab} to bring the results for “{words}” back",
                   lambda: results_table(app) is not None and message_cards(app.tree(), [words]), 10)
            t.note(f"Back after {tab} brought the results back")
        except Fail:
            problems.append(f"Back after {tab} did not bring the search results back")
    if problems:
        raise Fail(" | ".join(problems))


