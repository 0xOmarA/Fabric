"""The search switch's wait: which page the window shows tells which engine answers, and with the switch off a row
waits for nothing."""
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


class SwitchOff(unittest.TestCase):
    """A row calls the wait whatever the run: with the switch off it searches nothing."""

    def test_the_wait_does_nothing_unless_the_run_turned_the_switch_on(self) -> None:
        app = mock.Mock()
        for engine in (None, "blind-index"):
            with mock.patch.object(kit, "SEARCH_ENGINE", engine), mock.patch.object(search_switch.h, "open_results") as opened:
                search_switch.wait_until_the_file_answers(mock.Mock(), app, "word")
                opened.assert_not_called()

    def test_with_the_switch_on_it_searches_until_the_sort_is_enabled(self) -> None:
        pages = iter([tree(False), tree(False), tree(True), tree(True)])
        current = {"tree": tree(False)}
        app = mock.Mock()
        app.tree.side_effect = lambda: current["tree"]
        row = mock.Mock()
        row.wait.side_effect = lambda _what, _done, _limit: None

        def open_results(_t, _app, _word):
            current["tree"] = next(pages)

        with mock.patch.object(kit, "SEARCH_ENGINE", "search-file"), \
                mock.patch.object(search_switch.h, "open_results", side_effect=open_results) as opened, \
                mock.patch.object(search_switch.time, "sleep"):
            search_switch.wait_until_the_file_answers(row, app, "word")
        self.assertEqual(opened.call_count, 3)


if __name__ == "__main__":
    unittest.main()
