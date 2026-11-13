"""The shared first-run step (`steps.skip_first_run`) against a window that draws its pages the way the app may.

A first-run page's title can be read before its buttons are drawn, a footer button is drawn disabled while its page is
busy (`SetupPageView`: a held activity disables it), every page carries a disabled Back, and a press on a disabled
button changes nothing (the driver reports kAXErrorFailure as done; the row checks the outcome). The step must press
each page's own skip only once it is there and enabled, and fail within one bound of the page's title when it never
is, naming the page's buttons.

The window and the row are stand-ins on a clock of their own: the row's waits move that clock instead of sleeping, so
no check waits on real time.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_first_run.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402
import steps  # noqa: E402

# A button of a page: its title, the seconds after the page's title until it is drawn, and until it is enabled (None:
# never enabled).
Button = Tuple[str, float, Optional[float]]


class Clock:
    """Seconds since the window opened, moved only by the row's waits."""

    def __init__(self) -> None:
        self.now = 0.0


class Page:
    """One page: its title, a line of its own text, its buttons, and the button that leaves it."""

    def __init__(self, title: str, words: str, buttons: List[Button], leaves_by: str):
        self.title = title
        self.words = words
        self.buttons = buttons
        self.leaves_by = leaves_by


class Window:
    """The pages after a sign-in, one after another, as the outside driver reads them (`kit.App`'s `texts`, `find`,
    `tree`, `press`). Every page also carries a disabled Back, as the app's do."""

    def __init__(self, clock: Clock, pages: List[Page]):
        self.clock = clock
        self.pages = pages
        self.index = 0
        self.shown_at = 0.0
        self.presses: List[Tuple[str, bool]] = []

    def page(self) -> Optional[Page]:
        return self.pages[self.index] if self.index < len(self.pages) else None

    def drawn(self) -> List[Dict[str, Any]]:
        page = self.page()
        if page is None:
            return []
        since = self.clock.now - self.shown_at
        nodes = [{"role": "AXButton", "title": "Back", "enabled": False}]
        for title, drawn_after, enabled_after in page.buttons:
            if since >= drawn_after:
                nodes.append({"role": "AXButton", "title": title, "enabled": enabled_after is not None and since >= enabled_after})
        return nodes

    def texts(self) -> List[str]:
        page = self.page()
        if page is None:
            return ["Home"]
        return [page.title, page.words] + [node["title"] for node in self.drawn()]

    def tree(self) -> List[Dict[str, Any]]:
        return self.drawn()

    def find(self, role: Optional[str] = None, exact: Optional[str] = None, quick: bool = False, **_: Any) -> Optional[Dict[str, Any]]:
        return next((node for node in self.drawn() if node["role"] == role and node["title"] == exact), None)

    def press(self, query: str) -> None:
        title = dict(part.split("=", 1) for part in query.split(";"))["exact"]
        node = self.find(role="AXButton", exact=title)
        if node is None:
            raise kit.Fail(f"no element matches {query}")
        self.presses.append((title, node["enabled"]))
        page = self.page()
        if node["enabled"] and page is not None and title == page.leaves_by:
            self.index += 1
            self.shown_at = self.clock.now


class Row:
    """The row's waits, checks and notes over the window's clock: a wait reads its predicate, then moves the clock by
    its interval, as `kit.Row.wait` sleeps."""

    def __init__(self, clock: Clock):
        self.clock = clock
        self.notes: List[str] = []

    def wait(self, what: str, predicate: Callable[[], Any], timeout: float, interval: float = 0.25) -> Any:
        deadline = self.clock.now + timeout
        while True:
            value = predicate()
            if value:
                return value
            if self.clock.now > deadline:
                raise kit.Fail(f"{what} did not happen within {timeout:g} s")
            self.clock.now += interval

    def check(self, condition: bool, evidence: str) -> None:
        if not condition:
            raise kit.Fail(evidence)
        self.note(evidence)

    def note(self, text: str) -> None:
        self.notes.append(text)


def pages(notify: List[Button]) -> List[Page]:
    """Keep your messages safe, Get notified's two halves (their buttons `notify`, then the same with Continue), and
    You're signed in."""
    login = [(("Continue" if title == "Turn On Notifications" else title), drawn, enabled) for title, drawn, enabled in notify]
    return [
        Page("Keep your messages safe", "Save your recovery key", [("Later", 0.0, 0.0), ("Continue", 0.0, None)], "Later"),
        Page("Get notified", "Fabric can notify you about new messages", notify, "Not Now"),
        Page("Get notified", "Fabric can keep receiving messages", login, "Not Now"),
        Page("You're signed in", "You're signed in as alice", [("Done", 0.0, 0.0)], "Done"),
    ]


def skip(window_pages: List[Page]) -> Tuple[Window, Row, List[str]]:
    clock = Clock()
    window = Window(clock, window_pages)
    row = Row(clock)
    passed = steps.skip_first_run(row, window)  # type: ignore[arg-type]
    return window, row, passed


class SkipFirstRun(unittest.TestCase):
    def test_buttons_drawn_with_the_title_are_pressed_in_order(self) -> None:
        # Arrange
        drawn_at_once = pages([("Turn On Notifications", 0.0, 0.0), ("Not Now", 0.0, 0.0)])

        # Act
        window, _, passed = skip(drawn_at_once)

        # Assert
        self.assertEqual(passed, ["Keep your messages safe", "Get notified", "Get notified", "You're signed in"])
        self.assertEqual(window.presses, [("Later", True), ("Not Now", True), ("Not Now", True), ("Done", True)])

    def test_a_skip_drawn_after_the_title_is_waited_for_not_back(self) -> None:
        # Arrange
        late = pages([("Turn On Notifications", 1.5, 1.5), ("Not Now", 1.5, 1.5)])

        # Act
        window, _, passed = skip(late)

        # Assert
        self.assertEqual(passed, ["Keep your messages safe", "Get notified", "Get notified", "You're signed in"])
        self.assertEqual(window.presses, [("Later", True), ("Not Now", True), ("Not Now", True), ("Done", True)])

    def test_a_skip_drawn_disabled_is_pressed_only_once_enabled(self) -> None:
        # Arrange
        disabled_first = pages([("Turn On Notifications", 0.0, 2.0), ("Not Now", 0.0, 2.0)])

        # Act
        window, _, passed = skip(disabled_first)

        # Assert
        self.assertEqual(passed, ["Keep your messages safe", "Get notified", "Get notified", "You're signed in"])
        self.assertTrue(all(enabled for _, enabled in window.presses), window.presses)

    def test_a_page_that_never_offers_its_skip_enabled_fails_within_one_bound_naming_its_buttons(self) -> None:
        # Arrange
        clock = Clock()
        window = Window(clock, pages([("Turn On Notifications", 0.0, None), ("Not Now", 0.0, None)]))
        row = Row(clock)

        # Act
        with self.assertRaises(kit.Fail) as failure:
            steps.skip_first_run(row, window)  # type: ignore[arg-type]
        waited = clock.now - window.shown_at

        # Assert
        self.assertIn("“Get notified” did not offer Not Now, enabled, within 20 s", str(failure.exception))
        self.assertIn("('Not Now', False)", str(failure.exception))
        self.assertLessEqual(waited, steps.FIRST_RUN_PAGE_BOUND + 0.5)
        self.assertEqual(window.presses, [("Later", True)])

if __name__ == "__main__":
    unittest.main()
