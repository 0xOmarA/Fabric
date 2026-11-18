"""Rows that act on a transcript message (OWNER rows, 2026-11-17): A17's cleanup deletes only the messages step 1 left
failed, each found again just before its delete and checked gone afterwards, and B8's Show Menu fails when the place it
acted on holds another message just after, rather than reading that message's card. A stand-in transcript renumbers its
cells as a reflow does: a message joins or leaves and every path after it names another message, and a hook moves the
transcript between the row's read and its act.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_rows_stale_targets.py
"""

from __future__ import annotations

import subprocess
import sys
import unittest
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_a17 as a17  # noqa: E402
import rows_b8 as b8  # noqa: E402
from kit import Fail  # noqa: E402

TABLE = "w0/1/6"


class Transcript:
    """Messages in order; cell i's path is TABLE/i, so a message joining or leaving moves every later one."""

    def __init__(self, messages: List[Dict[str, Any]]):
        self.messages = messages
        self.before_act: Optional[Callable[[], None]] = None
        self.deleted: List[str] = []
        self.menus: List[str] = []

    def tree(self) -> List[Dict[str, Any]]:
        nodes: List[Dict[str, Any]] = [{"path": TABLE, "role": "AXTable", "title": "Messages"}]
        for i, m in enumerate(self.messages):
            path = f"{TABLE}/{i}"
            nodes.append({"path": path, "role": "AXCell", "description": m["words"], "title": "",
                          "actions": ["Name:Delete Message\nTarget:x\nSelector:y", "AXShowMenu"]})
            if m.get("failed"):
                nodes.append({"path": f"{path}/0", "role": "AXStaticText", "title": "Not delivered, The server refused the request."})
        return nodes

    def ax(self, command: str, query: str, *rest: str, check: bool = True) -> subprocess.CompletedProcess:
        if self.before_act is not None:
            hook, self.before_act = self.before_act, None
            hook()
        index = int(query.removeprefix("path=").rsplit("/", 1)[1])
        target = self.messages[index]
        if rest and rest[0].startswith("Name:Delete Message"):
            self.deleted.append(target["words"])
            del self.messages[index]
        elif rest and rest[0] == "AXShowMenu":
            self.menus.append(target["words"])
        return subprocess.CompletedProcess(["axdrive"], 0, "", "")


class Row:
    def __init__(self) -> None:
        self.notes: List[str] = []

    def note(self, words: str) -> None:
        self.notes.append(words)

    def wait(self, what: str, done: Callable[[], Any], timeout: float = 0) -> Any:
        found = done()
        if not found:
            raise Fail(f"{what} did not happen within {timeout} s")
        return found


def message(words: str, failed: bool = False) -> Dict[str, Any]:
    return {"words": f"alice, 9:41 PM, {words}", "failed": failed}


class A17Cleanup(unittest.TestCase):
    def test_two_failed_messages_are_deleted_and_nothing_else_though_each_delete_moves_the_rest(self) -> None:
        app = Transcript([message("hello"), message("first click refused 1", True), message("between"),
                          message("first click refused 2", True), message("after")])
        a17.leave_nothing_failed(Row(), app, "first click refused")
        self.assertEqual([m["words"] for m in app.messages],
                         ["alice, 9:41 PM, hello", "alice, 9:41 PM, between", "alice, 9:41 PM, after"])
        self.assertEqual(len(app.deleted), 2)

    def test_a_message_that_moves_in_between_read_and_delete_fails_the_row_instead_of_passing(self) -> None:
        app = Transcript([message("hello"), message("first click refused 1", True)])
        app.before_act = lambda: app.messages.insert(0, message("arrived just now"))
        with self.assertRaises(Fail) as raised:
            a17.leave_nothing_failed(Row(), app, "first click refused")
        self.assertIn("may have removed another message", str(raised.exception))


class B8ShowMenu(unittest.TestCase):
    def find(self, app: Transcript, text: str) -> Callable[[], Optional[Dict[str, Any]]]:
        return lambda: next((n for n in app.tree() if n["role"] == "AXCell" and text in n["description"]), None)

    def test_the_menu_opens_on_the_message_found_just_before(self) -> None:
        app = Transcript([message("earlier"), message("read me abc")])
        b8.show_menu_on(app, self.find(app, "read me abc"), "read me abc")
        self.assertEqual(app.menus, ["alice, 9:41 PM, read me abc"])

    def test_a_transcript_that_moves_under_show_menu_fails_rather_than_reading_another_card(self) -> None:
        # A message arrives above: the earlier one now sits where "read me" was, and its card would read "Not seen yet"
        # and, after the receipt, "Seen by 1", as the right one's does.
        app = Transcript([message("earlier"), message("read me abc")])
        app.before_act = lambda: app.messages.insert(0, message("arrived just now"))
        with self.assertRaises(Fail) as raised:
            b8.show_menu_on(app, self.find(app, "read me abc"), "read me abc")
        self.assertIn("may have reached another message", str(raised.exception))


if __name__ == "__main__":
    unittest.main()
