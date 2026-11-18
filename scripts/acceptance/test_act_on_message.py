"""The kit's one way to act on a transcript message (`kit.act_on_message`, `kit.act_again`; OWNER rows, 2026-11-18):
the message is found at the moment of the act, never at a path read before; a move since the row looked is said in
the evidence; a read back fails an act the transcript moved under. A stand-in transcript renumbers its cells as a
reflow does: a message that joins above moves every later one, and a hook moves it between the find and the act.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_act_on_message.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402
from kit import Fail  # noqa: E402

TABLE = "w0/1/6"


class Row:
    def __init__(self) -> None:
        self.notes: List[str] = []

    def note(self, words: str) -> None:
        self.notes.append(words)


class Transcript:
    """Messages in order; cell i's path is TABLE/i, its Edit button TABLE/i/0. `during_act` runs inside the act, before
    it lands (the transcript moving under it); `after_act` just after it lands."""

    def __init__(self, *words: str):
        self.messages = [f"bob, 9:41 PM, {w}" for w in words]
        self.row = Row()
        self.during_act: Optional[Callable[[], None]] = None
        self.after_act: Optional[Callable[[], None]] = None
        self.acted: List[str] = []

    def tree(self) -> List[Dict[str, Any]]:
        nodes: List[Dict[str, Any]] = [{"path": TABLE, "role": "AXTable", "description": "Messages"}]
        for i, m in enumerate(self.messages):
            nodes.append({"path": f"{TABLE}/{i}", "role": "AXCell", "title": "", "description": m, "actions": ["AXShowMenu"]})
            nodes.append({"path": f"{TABLE}/{i}/0", "role": "AXButton", "title": "", "description": "Edit"})
        return nodes

    def press(self, query: str) -> str:
        if self.during_act is not None:
            hook, self.during_act = self.during_act, None
            hook()
        path = query.removeprefix("path=")
        index = int(path.split("/")[3])
        reached = self.messages[index] + (" (Edit)" if path.count("/") == 4 else "")
        self.acted.append(reached)
        if self.after_act is not None:
            hook, self.after_act = self.after_act, None
            hook()
        return reached

    def cell(self, words: str) -> Callable[[], Optional[Dict[str, Any]]]:
        return lambda: next((n for n in self.tree() if n["role"] == "AXCell" and words in n["description"]), None)


def edit_button(app: Transcript) -> Callable[[Dict[str, Any]], Optional[Dict[str, Any]]]:
    return lambda cell: next((n for n in app.tree() if n["path"].startswith(cell["path"] + "/")
                              and n["role"] == "AXButton"), None)


class FoundAtTheAct(unittest.TestCase):
    def test_a_message_that_moved_since_the_row_looked_is_acted_on_where_it_is_now(self) -> None:
        app = Transcript("earlier", "the one")
        seen = app.cell("the one")()["path"]
        app.messages.insert(0, "bob, 9:40 PM, arrived after the row looked")
        reached = kit.act_on_message(app, "the press", app.cell("the one"), lambda query, _: app.press(query),
                                     last_seen=seen)
        self.assertEqual(reached, "bob, 9:41 PM, the one")
        self.assertTrue(any(f"{seen} -> {TABLE}/2" in n and "moved" in n for n in app.row.notes), app.row.notes)

    def test_a_message_where_the_row_saw_it_is_acted_on_with_nothing_noted(self) -> None:
        app = Transcript("earlier", "the one")
        seen = app.cell("the one")()["path"]
        kit.act_on_message(app, "the press", app.cell("the one"), lambda query, _: app.press(query), last_seen=seen)
        self.assertEqual((app.acted, app.row.notes), (["bob, 9:41 PM, the one"], []))

    def test_the_act_gets_the_element_as_it_is_now(self) -> None:
        app = Transcript("the one")
        got: List[Dict[str, Any]] = []
        app.messages.insert(0, "bob, 9:40 PM, before")
        kit.act_on_message(app, "the press", app.cell("the one"), lambda query, node: got.append(node) or app.press(query))
        self.assertEqual(got[0]["path"], f"{TABLE}/1")

    def test_the_part_is_found_inside_the_message_found_at_the_act(self) -> None:
        app = Transcript("earlier", "the one")
        app.messages.insert(0, "bob, 9:40 PM, before")
        reached = kit.act_on_message(app, "the Edit button", app.cell("the one"), lambda query, _: app.press(query),
                                     part=edit_button(app))
        self.assertEqual(reached, "bob, 9:41 PM, the one (Edit)")

    def test_a_message_not_shown_fails_with_the_rows_sentence(self) -> None:
        app = Transcript("earlier")
        with self.assertRaises(Fail) as raised:
            kit.act_on_message(app, "the press", app.cell("the one"), lambda query, _: app.press(query),
                               gone="the row's own words")
        self.assertEqual(str(raised.exception), "the row's own words")
        self.assertEqual(app.acted, [])

    def test_a_message_without_the_part_fails_and_nothing_is_acted_on(self) -> None:
        app = Transcript("the one")
        with self.assertRaises(Fail) as raised:
            kit.act_on_message(app, "the press", app.cell("the one"), lambda query, _: app.press(query),
                               part=lambda cell: None)
        self.assertIn("not the part of it", str(raised.exception))
        self.assertEqual(app.acted, [])


class ReadBack(unittest.TestCase):
    def test_a_transcript_that_moves_under_the_act_fails_the_row(self) -> None:
        app = Transcript("earlier", "the one")
        app.during_act = lambda: app.messages.insert(0, "bob, 9:40 PM, arrived during the act")
        with self.assertRaises(Fail) as raised:
            kit.act_on_message(app, "Show Menu", app.cell("the one"), lambda query, _: app.press(query), read_back=True)
        self.assertIn("may have reached another message", str(raised.exception))
        self.assertEqual(app.acted, ["bob, 9:41 PM, earlier"])

    def test_a_message_gone_after_the_act_fails_the_read_back(self) -> None:
        app = Transcript("the one")
        app.after_act = lambda: app.messages.clear()
        with self.assertRaises(Fail) as raised:
            kit.act_on_message(app, "Show Menu", app.cell("the one"), lambda query, _: app.press(query), read_back=True)
        self.assertIn("no longer shows", str(raised.exception))

    def test_a_message_that_stays_passes_the_read_back(self) -> None:
        app = Transcript("earlier", "the one")
        self.assertEqual(kit.act_on_message(app, "Show Menu", app.cell("the one"), lambda query, _: app.press(query),
                                            read_back=True), "bob, 9:41 PM, the one")

    def test_without_read_back_a_message_meant_to_go_may_go(self) -> None:
        app = Transcript("the one")
        app.after_act = lambda: app.messages.clear()
        self.assertEqual(kit.act_on_message(app, "Delete", app.cell("the one"), lambda query, _: app.press(query)),
                         "bob, 9:41 PM, the one")


class ActAgain(unittest.TestCase):
    def test_an_element_is_found_again_by_its_role_and_name(self) -> None:
        app = Transcript("earlier", "the one")
        node = app.cell("the one")()
        app.messages.insert(0, "bob, 9:40 PM, before")
        self.assertEqual(kit.act_again(app, "the press", node, lambda query, _: app.press(query)), "bob, 9:41 PM, the one")
        self.assertTrue(app.row.notes)

    def test_an_element_without_a_name_fails_rather_than_use_its_old_path(self) -> None:
        app = Transcript("the one")
        with self.assertRaises(Fail) as raised:
            kit.act_again(app, "the press", {"path": f"{TABLE}/0", "role": "AXLink", "title": "", "description": ""},
                          lambda query, _: app.press(query))
        self.assertIn("no name", str(raised.exception))
        self.assertEqual(app.acted, [])


class Windows:
    """Windows in order (w0, w1, …), the main one titled after its conversation with the transcript at <window>/1/6; an
    act may open a window in front of it (the profile card as a window of its own), renumbering the main one."""

    def __init__(self, *words: str):
        self.titles = ["Profile path"]
        self.messages = [f"bob, 9:41 PM, {w}" for w in words]
        self.row = Row()
        self.opens: Optional[str] = None
        self.moves = False

    def table(self) -> str:
        return f"w{self.titles.index('Profile path')}/1/6"

    def tree(self) -> List[Dict[str, Any]]:
        nodes: List[Dict[str, Any]] = [{"path": f"w{i}", "role": "AXWindow", "title": t, "description": ""}
                                       for i, t in enumerate(self.titles)]
        for i, m in enumerate(self.messages):
            nodes.append({"path": f"{self.table()}/{i}", "role": "AXCell", "title": "", "description": m})
        return nodes

    def click(self, query: str) -> str:
        if self.opens is not None:
            self.titles.insert(0, self.opens)
        if self.moves:
            self.messages.insert(0, "bob, 9:40 PM, arrived during the click")
        return query

    def cell(self, words: str) -> Callable[[], Optional[Dict[str, Any]]]:
        return lambda: next((n for n in self.tree() if n["role"] == "AXCell" and words in n["description"]), None)


class ReadBackWithinItsWindow(unittest.TestCase):
    def test_a_window_the_act_opens_in_front_does_not_count_as_a_move(self) -> None:
        # B24, 2026-11-18: the click on Bob's name opened his card as a window; the message went from w0/… to w1/….
        app = Windows("Lunch at noon?")
        app.opens = "Bob"
        kit.act_on_message(app, "the click on Bob's name", app.cell("Lunch"), lambda query, _: app.click(query),
                           read_back=True)
        self.assertEqual(app.cell("Lunch")()["path"], "w1/1/6/0")

    def test_a_message_that_moves_within_its_window_still_fails_when_a_window_opens_too(self) -> None:
        app = Windows("earlier", "Lunch at noon?")
        app.opens, app.moves = "Bob", True
        with self.assertRaises(Fail) as raised:
            kit.act_on_message(app, "the click on Bob's name", app.cell("Lunch"), lambda query, _: app.click(query),
                               read_back=True)
        self.assertIn("may have reached another message", str(raised.exception))

    def test_the_same_place_in_another_window_is_not_the_same_place(self) -> None:
        app = Windows("Lunch at noon?")
        other = {"path": "w1/1/6/0", "role": "AXCell", "title": "", "description": "bob, 9:41 PM, Lunch at noon?"}
        found = iter([app.cell("Lunch")(), other])

        def tree() -> List[Dict[str, Any]]:
            return Windows.tree(app) + [{"path": "w1", "role": "AXWindow", "title": "Another conversation", "description": ""}]

        app.tree = tree  # type: ignore[method-assign]
        with self.assertRaises(Fail):
            kit.act_on_message(app, "Show Menu", lambda: next(found), lambda query, _: app.click(query), read_back=True)

    def test_the_place_is_the_windows_title_and_the_path_below_it(self) -> None:
        tree = [{"path": "w1", "role": "AXWindow", "title": "Profile path", "description": ""}]
        self.assertEqual(kit.window_place(tree, "w1/1/6/0/5"), ("Profile path", "1/6/0/5"))
        self.assertEqual(kit.window_place([], "w0/1/6"), (None, "1/6"))


if __name__ == "__main__":
    unittest.main()
