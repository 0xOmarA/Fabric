"""How row B53 judges a thread card's opening (rows_b53.judge_opening).

A first opening: ticks before the card's table appears are not judged; once it appears, a tick whose card draws
no row of the thread fails (the card's header over an empty list). A switch: from the first tick, a tick whose card draws
neither the shown thread nor the new one fails (develop 4ddd5c3ea2 at 23:00: three ticks, 26 to 28, drew neither). A
thread never drawn fails; a tick without tables (a driver that does not read them) is a failure of the read.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_b53.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402
import rows_b53 as b53  # noqa: E402

ROOM = "!room:example.org"
FIRST_ID, SECOND_ID = "$first:example.org", "$second:example.org"
MAIN = {"table": "TimelineTableView", "tableLabel": "Messages", "loaded": 6}
CARD = {"table": "TimelineTableView", "tableLabel": "Messages", "loaded": 0}
FIRST = ["the first plan", "reply 1 to the first plan"]
SECOND = ["the second plan", "reply 1 to the second plan"]


def row(text: str, drawn: bool = True) -> Dict[str, Any]:
    thread = FIRST_ID if text in FIRST else SECOND_ID if text in SECOND else None
    return {"label": f"bob, 11:00 PM, {text}", "event": text, "room": ROOM, "thread": thread, "text": drawn}


def tick(n: int, rows: List[Dict[str, Any]], tables: List[Dict[str, Any]]) -> Dict[str, Any]:
    return {"tick": n, "at": n / 60, "rows": [row("hello")] + rows, "tables": tables}


class FirstOpening(unittest.TestCase):
    def judge(self, ticks: List[Dict[str, Any]]) -> List[str]:
        return b53.judge_opening(ticks, 1, ROOM, FIRST_ID, None)[0]

    def test_a_card_that_draws_its_thread_with_its_table_passes(self) -> None:
        ticks = [tick(0, [], [MAIN]), tick(1, [], [MAIN]), tick(2, [row(FIRST[0])], [MAIN, CARD]), tick(3, [row(FIRST[0])], [MAIN, CARD])]
        self.assertEqual(self.judge(ticks), [])

    def test_a_table_over_an_empty_column_fails(self) -> None:
        ticks = [tick(0, [], [MAIN]), tick(1, [], [MAIN, CARD]), tick(2, [row(FIRST[0])], [MAIN, CARD])]
        problems = self.judge(ticks)
        self.assertEqual(len(problems), 1)
        self.assertIn("tick 1", problems[0])
        self.assertIn("the card's table is drawn", problems[0])

    def test_a_conversation_copy_cannot_fill_the_card(self) -> None:
        duplicate = dict(row(FIRST[0]), thread=None)
        ticks = [tick(0, [], [MAIN]), tick(1, [duplicate], [MAIN, CARD]), tick(2, [row(FIRST[0])], [MAIN, CARD])]
        self.assertIn("tick 1", self.judge(ticks)[0])

    def test_a_row_without_its_text_drawn_fails(self) -> None:
        ticks = [tick(0, [], [MAIN]), tick(1, [row(FIRST[0], drawn=False)], [MAIN, CARD]), tick(2, [row(FIRST[0])], [MAIN, CARD])]
        self.assertEqual(len(self.judge(ticks)), 1)

    def test_no_new_table_fails(self) -> None:
        ticks = [tick(0, [], [MAIN]), tick(1, [row(FIRST[0])], [MAIN])]
        self.assertTrue(any("the card's table was not found" in p for p in self.judge(ticks)))

    def test_a_tick_without_tables_is_a_failed_read(self) -> None:
        with self.assertRaises(kit.Fail):
            self.judge([{"tick": 0, "at": 0.0, "rows": []}])


class Switch(unittest.TestCase):
    def judge(self, ticks: List[Dict[str, Any]]) -> List[str]:
        return b53.judge_opening(ticks, 2, ROOM, SECOND_ID, FIRST_ID)[0]

    def test_the_old_thread_kept_until_the_new_one_draws_passes(self) -> None:
        both = [MAIN, CARD]
        ticks = [tick(0, [row(FIRST[0]), row(FIRST[1])], both), tick(1, [row(FIRST[0])], both), tick(2, [row(SECOND[0])], both)]
        self.assertEqual(self.judge(ticks), [])

    def test_ticks_that_draw_neither_thread_fail(self) -> None:
        both = [MAIN, CARD]
        ticks = ([tick(n, [row(FIRST[0])], both) for n in range(26)] + [tick(n, [], both) for n in (26, 27, 28)]
                 + [tick(29, [row(SECOND[0])], both)])
        problems = self.judge(ticks)
        self.assertEqual([p.split(" ")[1] for p in problems], ["26", "27", "28"])
        self.assertIn("either thread", problems[0])

    def test_the_new_thread_never_drawn_fails(self) -> None:
        both = [MAIN, CARD]
        ticks = [tick(0, [row(FIRST[0])], both), tick(1, [row(FIRST[0])], both)]
        self.assertTrue(any("never drawn" in p for p in self.judge(ticks)))


if __name__ == "__main__":
    unittest.main()
