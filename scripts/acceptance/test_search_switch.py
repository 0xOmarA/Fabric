"""Search rows wait for the file with the default or an explicit choice of the file."""
import unittest
from unittest import mock

import kit
import search_switch


def tree(enabled: bool) -> list:
    """A results page whose sort control is `enabled`, among other controls."""
    return [
        {"role": "AXButton", "description": "Clear filters", "enabled": True},
        {"role": "AXPopUpButton", "description": "Sorted by", "title": "", "value": "Newest", "enabled": enabled},
    ]


class FileAnswers(unittest.TestCase):
    """The page's Sorted by control, enabled or not, is the answer; a page without one is no answer."""

    def test_an_enabled_sort_means_the_file_and_a_disabled_one_todays_engine(self) -> None:
        self.assertIs(search_switch.file_answers(tree(True)), True)
        self.assertIs(search_switch.file_answers(tree(False)), False)

    def test_no_sort_control_is_no_answer_and_a_static_text_saying_sorted_by_is_not_the_control(self) -> None:
        self.assertIsNone(search_switch.file_answers([{"role": "AXButton", "description": "Clear filters", "enabled": True}]))
        self.assertIsNone(search_switch.file_answers([{"role": "AXStaticText", "value": "Sorted by", "enabled": True}]))

    def test_the_title_names_the_control_when_the_description_is_empty(self) -> None:
        self.assertIs(search_switch.file_answers([{"role": "AXPopUpButton", "description": "", "title": "Sorted by", "enabled": True}]), True)


class WaitForMove(unittest.TestCase):
    def test_the_earlier_engine_skips_the_wait(self) -> None:
        with mock.patch.object(kit, "SEARCH_ENGINE", "blind-index"), mock.patch.object(search_switch.h, "open_results") as opened:
            search_switch.wait_until_the_file_answers(mock.Mock(), mock.Mock(), "word")
            opened.assert_not_called()

    def test_the_default_and_the_explicit_file_choice_wait_for_the_sort(self) -> None:
        for engine in (None, "search-file"):
            with self.subTest(engine=engine), mock.patch.object(kit, "SEARCH_ENGINE", engine):
                self.check_wait_for_sort()

    def check_wait_for_sort(self) -> None:
        pages = iter([tree(False), tree(False), tree(True), tree(True)])
        current = {"tree": tree(False)}
        app = mock.Mock()
        app.tree.side_effect = lambda: current["tree"]
        row = mock.Mock()
        row.wait.side_effect = lambda _what, _done, _limit: None

        def open_results(_t, _app, _word):
            current["tree"] = next(pages)

        with mock.patch.object(search_switch.h, "open_results", side_effect=open_results) as opened, \
                mock.patch.object(search_switch.time, "sleep"):
            search_switch.wait_until_the_file_answers(row, app, "word")
        self.assertEqual(opened.call_count, 3)


if __name__ == "__main__":
    unittest.main()
