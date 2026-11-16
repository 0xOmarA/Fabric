"""Row F3 answers a program's ask in Settings › Agents' ask card (`mcp_client.answer_ask`). The card's title and its
sentence are SwiftUI texts, which Accessibility gives as static texts carrying their words in their value, with no
title or description; the buttons carry theirs in their title. These trees are made up in that shape."""

from __future__ import annotations

import unittest
from typing import Any, Callable, Dict, List, Optional

import kit
import mcp_client


class FakeRow:
    """A row whose wait asks the predicate a few times, then fails as `kit.Row.wait` does."""

    bundle = "/nonexistent/Fabric.app"

    def __init__(self) -> None:
        self.notes: List[str] = []

    def wait(self, what: str, predicate: Callable[[], Any], timeout: float, interval: float = 0.25) -> Any:
        for _ in range(3):
            value = predicate()
            if value:
                return value
        raise kit.Fail(f"{what} did not happen within {timeout:g} s")

    def note(self, text: str) -> None:
        self.notes.append(text)


class FakeApp:
    """A window whose tree is fixed; presses are recorded."""

    def __init__(self, tree: List[Dict[str, Any]]) -> None:
        self.lines = tree
        self.pressed: List[str] = []

    def tree(self, depth: int = 60) -> List[Dict[str, Any]]:
        return self.lines

    def press(self, query: str) -> None:
        self.pressed.append(query)

    def menu(self, path: str) -> None:
        raise AssertionError(f"Settings is open; nothing should choose {path}")

    def ax(self, *arguments: Any, check: bool = True) -> None:
        raise AssertionError("Settings › Agents is shown; no row should be selected")


def node(path: str, role: str, title: str = "", description: str = "", value: str = "") -> Dict[str, Any]:
    return {"path": path, "role": role, "title": title, "description": description, "value": value}


AGENTS_PANE = [
    node("w/1", "AXCheckBox", title=mcp_client.LET_APPS),
    node("w/2", "AXStaticText", value="Apps"),
]
CARD = [
    node("w/3", "AXStaticText", value="Waiting for your approval"),
    node("w/4", "AXStaticText", value="These apps want to do something other people will see."),
    node("w/5", "AXStaticText", value="Notes Helper wants to rename a conversation for you."),
    node("w/6", "AXStaticText", value="Conversation"),
    node("w/7", "AXButton", title="Don't Allow"),
    node("w/8", "AXButton", title="Allow"),
]


class AskCardTests(unittest.TestCase):
    def setUp(self) -> None:
        self.plist_value: Optional[Callable[..., Any]] = mcp_client.kit.plist_value
        mcp_client.kit.plist_value = lambda bundle, key: "Fabric"

    def tearDown(self) -> None:
        mcp_client.kit.plist_value = self.plist_value

    def test_the_card_is_found_by_its_title_text_and_allow_is_pressed(self) -> None:
        app = FakeApp(AGENTS_PANE[:1] + CARD + AGENTS_PANE[1:])
        row = FakeRow()

        sentence = mcp_client.answer_ask(row, app)

        self.assertEqual(sentence, "Notes Helper wants to rename a conversation for you.")
        self.assertEqual(app.pressed, ["path=w/8"])

    def test_dont_allow_presses_the_card_s_dont_allow(self) -> None:
        app = FakeApp(AGENTS_PANE + CARD)

        mcp_client.answer_ask(FakeRow(), app, allow=False)

        self.assertEqual(app.pressed, ["path=w/7"])

    def test_no_card_fails_naming_what_the_pane_shows(self) -> None:
        app = FakeApp(AGENTS_PANE)

        with self.assertRaises(kit.Fail) as failure:
            mcp_client.answer_ask(FakeRow(), app)

        self.assertIn("the ask card in Settings › Agents did not happen", str(failure.exception))
        self.assertIn(f"the window shows: {mcp_client.LET_APPS} | Apps", str(failure.exception))
        self.assertEqual(app.pressed, [])


if __name__ == "__main__":
    unittest.main()
