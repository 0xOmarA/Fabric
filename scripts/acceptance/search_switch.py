"""The search switch as a row sees it: with the run's switch on (`run.py --search-engine search-file`), a search row first
waits until the search file answers the account, so it proves the file and not today's engine.

The window says which engine answers without naming one: the results page's "Sorted by" control is enabled only when
the engine answering the whole account offers more than one order, and today's engine offers Newest alone, while the
search file offers Most Relevant, Newest and Oldest (`SeamResultsSource.sorts`, which reads the gate on every first
page). So the file answers once a search's "Sorted by" is enabled; until the move has written every conversation it
stays disabled. Nothing is read from outside the window, and no driver command is added.
"""

from __future__ import annotations

import time
from typing import Any, Dict, List, Optional

import kit
import rows_h as h
from kit import Fail, Row

# The accessible name of the results page's sort control (`searchPageSortedBy`).
SORTED_BY = "Sorted by"
# The roles the sort control may carry: a pop-up button for VoiceOver, a button for some readers.
SORT_ROLES = ("AXPopUpButton", "AXMenuButton", "AXButton")
# How long the move may take before a row gives up: the yardstick's 10,000-message account moved in about a minute.
MOVE_LIMIT = 300.0
# The rest between two searches while the move runs.
MOVE_POLL = 5.0


def label(node: Dict[str, Any]) -> str:
    """The name an assistive tool reads for `node`: its description, else its title, else its value, as the search rows
    read names (`search_rows.label`, which imports this module, so it is not imported from there)."""
    return (node.get("description") or node.get("title") or node.get("value") or "").translate(kit.NAME_MARKS).strip()


def file_answers(tree: List[Dict[str, Any]]) -> Optional[bool]:
    """Whether the results page in `tree` is answered by the search file: True when its "Sorted by" control is enabled,
    False when it is shown disabled, None when the page shows no such control."""
    control = next((n for n in tree if n.get("role") in SORT_ROLES and label(n) == SORTED_BY), None)
    if control is None:
        return None
    return bool(control.get("enabled"))


def switch_on() -> bool:
    """Whether this run turned the search switch on."""
    return kit.SEARCH_ENGINE == "search-file"


def wait_until_the_file_answers(t: Row, app: kit.App, word: str, limit: float = MOVE_LIMIT) -> None:
    """With the switch on, searches `word` every few seconds until the search file answers the account (see the module's
    note), and fails after `limit` seconds; with the switch off, does nothing, so a row calls it unconditionally."""
    if not switch_on():
        return
    start = time.monotonic()
    while True:
        h.open_results(t, app, word)
        t.wait("the results page's Sorted by control", lambda: file_answers(app.tree()) is not None, 30)
        if file_answers(app.tree()):
            t.note(f"the search file answers the account after {time.monotonic() - start:.0f} s")
            return
        if time.monotonic() - start > limit:
            raise Fail(f"the search file did not answer the account within {limit:.0f} s: Sorted by stays disabled")
        time.sleep(MOVE_POLL)
