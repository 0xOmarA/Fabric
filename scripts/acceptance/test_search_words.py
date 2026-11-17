"""How rows H4 and H5 judge a search's results (rows_h4_h5_h16.py): a word is whole, a word's beginning or the inside
of a word, compared without case or accents; a results list fails on an inside-word card, a missing whole-word message,
a whole-word message below one that is not, and a card of no message the row sent.

Run: cd scripts/acceptance && /usr/bin/python3 -m unittest test_search_words
"""

from __future__ import annotations

import unittest

import rows_h4_h5_h16 as rows

SENT = {"the research is done": "a", "researcher notes": "a", "searchlight": "a", "we search daily": "a",
        "Search results": "a", "modern art wins": "a"}


class HoldsTests(unittest.TestCase):
    def test_the_owners_example_is_inside_a_word(self) -> None:
        self.assertEqual(rows.holds("the research is done", "search"), "inside")
        self.assertEqual(rows.holds("researcher notes", "search"), "inside")

    def test_whole_words_compound_parts_case_and_accents(self) -> None:
        self.assertEqual(rows.holds("Search results", "search"), "whole")
        self.assertEqual(rows.holds("the x-ray came back", "x"), "whole")
        self.assertEqual(rows.holds("Café open", "cafe"), "whole")
        self.assertEqual(rows.holds("note 5 here", "5"), "whole")

    def test_a_words_beginning_and_absence(self) -> None:
        self.assertEqual(rows.holds("searchlight", "search"), "beginning")
        self.assertEqual(rows.holds("invoice 1234567890", "1"), "beginning")
        self.assertEqual(rows.holds("modern art wins", "search"), "absent")


class JudgeTests(unittest.TestCase):
    def test_whole_words_first_then_beginnings_pass_with_a_note(self) -> None:
        problems, notes = rows.judge("search", ["room, bob, Search results", "room, bob, we search daily",
                                                "room, bob, searchlight"], SENT)
        self.assertEqual(problems, [])
        self.assertIn("searchlight", " ".join(notes))

    def test_an_inside_word_card_fails(self) -> None:
        problems, _ = rows.judge("search", ["r, we search daily", "r, Search results", "r, the research is done"], SENT)
        self.assertEqual(len(problems), 1)
        self.assertIn("only inside a word", problems[0])

    def test_a_missing_whole_word_message_fails(self) -> None:
        problems, _ = rows.judge("search", ["r, we search daily"], SENT)
        self.assertEqual(problems, ["“Search results” (a) holds “search” as a word and is not listed"])

    def test_a_whole_word_below_a_beginning_fails(self) -> None:
        problems, _ = rows.judge("search", ["r, we search daily", "r, searchlight", "r, Search results"], SENT)
        self.assertEqual(len(problems), 1)
        self.assertIn("listed at 3 of the messages, below “searchlight”", problems[0])

    def test_an_empty_list_fails_on_every_whole_word_message(self) -> None:
        problems, _ = rows.judge("search", [], SENT)
        self.assertEqual(len(problems), 2)

    def test_a_conversation_card_is_judged_by_its_name(self) -> None:
        problems, notes = rows.judge("search", ["Searchlight crew, 3 members", "r, we search daily", "r, Search results"], SENT)
        wrong, _ = rows.judge("search", ["Research desk, 3 members", "r, we search daily", "r, Search results"], SENT)
        self.assertEqual(problems, [])
        self.assertIn("the conversation “Searchlight crew”", notes)
        self.assertEqual(len(wrong), 1)
        self.assertIn("no message the row sent whose name has no word beginning", wrong[0])

    def test_a_conversation_card_does_not_break_the_order_of_the_messages(self) -> None:
        problems, _ = rows.judge("search", ["Searchlight crew", "r, we search daily", "r, Search results", "r, searchlight"],
                                 SENT)
        self.assertEqual(problems, [])


if __name__ == "__main__":
    unittest.main()
