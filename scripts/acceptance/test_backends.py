"""Checks of the driver's backend choice and of the comparison of the two backends (backends.py)."""

from __future__ import annotations

import unittest

import backends


def node(path: str, role: str, title: str = "", **fields: object) -> dict:
    line = {"path": path, "role": role, "subrole": "", "title": title, "description": "", "value": "", "placeholder": "",
            "identifier": "", "enabled": True, "focused": False, "actions": [], "valueSettable": False, "children": 0}
    line.update(fields)
    return line


class ChoiceChecks(unittest.TestCase):
    def test_auto_takes_the_outside_backend_on_a_lit_screen_and_the_in_app_one_while_locked(self) -> None:
        self.assertEqual(backends.choose("auto", locked=False), backends.OUTSIDE)
        self.assertEqual(backends.choose("auto", locked=True), backends.IN_APP)

    def test_a_backend_asked_for_is_used_whatever_the_screen(self) -> None:
        self.assertEqual(backends.choose("outside", locked=True), backends.OUTSIDE)
        self.assertEqual(backends.choose("in-app", locked=False), backends.IN_APP)

    def test_an_unknown_backend_is_refused(self) -> None:
        with self.assertRaises(ValueError):
            backends.choose("inside", locked=False)

    def test_the_backend_line_says_why_it_was_chosen(self) -> None:
        self.assertIn("--driver auto, the screen is locked", backends.describe(backends.IN_APP, locked=True))
        self.assertIn("--driver auto, the screen is lit", backends.describe(backends.OUTSIDE, locked=False))
        self.assertIn("--driver in-app", backends.describe(backends.IN_APP, locked=False, requested="in-app"))

    def test_only_an_outside_run_says_it_can_be_the_record(self) -> None:
        self.assertIn("can be the record", backends.describe(backends.OUTSIDE, locked=False))
        self.assertIn("not the record", backends.describe(backends.IN_APP, locked=True))
        self.assertNotIn("can be the record", backends.describe(backends.IN_APP, locked=True))


class TreeDifferenceChecks(unittest.TestCase):
    def test_equal_trees_have_no_difference(self) -> None:
        tree = [node("w0", "AXWindow", "Fabric", children=1), node("w0/0", "AXButton", "Send")]
        self.assertEqual(backends.tree_differences(tree, [dict(n) for n in tree]), [])

    def test_rows_only_one_backend_lists_are_named_once_with_what_lies_below(self) -> None:
        outside = [node("w0", "AXWindow", "Fabric", children=1), node("w0/0", "AXTable", "Rooms")]
        inside = [node("w0", "AXWindow", "Fabric", children=1), node("w0/0", "AXTable", "Rooms", children=1),
                  node("w0/0/0", "AXRow", "General", children=1), node("w0/0/0/0", "AXCell", "General")]
        found = backends.tree_differences(outside, inside)
        self.assertEqual(found, [
            "AXTable “Rooms” at w0/0: children outside 0, in-app 1",
            "only in-app: AXRow “General” at in-app path w0/0/0 with 1 element below it",
        ])

    def test_an_extra_element_does_not_shift_the_comparison_of_its_siblings(self) -> None:
        outside = [node("w0", "AXWindow", children=2), node("w0/0", "AXButton", "Back"), node("w0/1", "AXButton", "Send")]
        inside = [node("w0", "AXWindow", children=3), node("w0/0", "AXButton", "Back"), node("w0/1", "AXGroup"),
                  node("w0/2", "AXButton", "Send", enabled=False)]
        found = backends.tree_differences(outside, inside)
        self.assertEqual(found, [
            "AXWindow at w0: children outside 2, in-app 3",
            "only in-app: AXGroup at in-app path w0/1",
            "AXButton “Send” at w0/1: enabled outside True, in-app False",
        ])


class ComparisonChecks(unittest.TestCase):
    def test_a_tree_that_changed_between_the_outside_walks_is_not_compared(self) -> None:
        comparison = backends.Comparison()
        walks = iter([[node("w0", "AXWindow", "A")], [node("w0", "AXWindow", "B")]] * 3)
        comparison.trees(lambda: next(walks), lambda: [node("w0", "AXWindow", "C")])
        self.assertEqual((comparison.walks, comparison.unsettled, comparison.order), (0, 1, []))

    def test_a_difference_seen_in_several_walks_is_listed_once_with_its_count(self) -> None:
        comparison = backends.Comparison()
        for _ in range(2):
            comparison.trees(lambda: [node("w0", "AXWindow", "A")], lambda: [node("w0", "AXWindow", "B")])
        report = comparison.report()
        self.assertEqual(report[1:], ["AXWindow “A” at w0: title outside 'A', in-app 'B' (in 2 walks)"])
        self.assertTrue(report[0].startswith("2 tree walks compared"))

    def test_a_query_each_backend_resolves_differently_is_a_difference(self) -> None:
        comparison = backends.Comparison()
        comparison.query("press", "label=Send", node("w0/1", "AXButton", "Send"), node("w0/1", "AXButton", "Send"))
        comparison.query("press", "label=Back", node("w0/0", "AXButton", "Back"), None)
        self.assertEqual(comparison.order, [
            "press label=Back: the in-app backend finds no element; the other finds AXButton “Back”"])


class MeasurementChecks(unittest.TestCase):
    def test_a_measuring_row_makes_no_in_app_request(self) -> None:
        import pathlib
        from unittest import mock
        import kit
        row = mock.Mock(driver=backends.IN_APP, comparison=None, in_app_steps=[], measures=True, id="I4")
        app = kit.App(row, 4242, socket=pathlib.Path("/private/tmp/fabric-acceptance/7/I4/root/driver/socket"))
        with mock.patch.object(kit, "run") as ran:
            with self.assertRaises(kit.SetupError):
                app.tree()
            with self.assertRaises(kit.SetupError):
                app.in_app_menu("label=Space", "Browse Conversations", "Space menu")
        ran.assert_not_called()

    def test_a_tree_read_that_outlasts_its_bound_is_a_failed_read(self) -> None:
        import subprocess
        from unittest import mock
        import kit
        row = mock.Mock(driver=backends.OUTSIDE, comparison=None, driver_check=None, in_app_steps=[], measures=False, id="K21")
        app = kit.App(row, 4242)
        late = subprocess.TimeoutExpired(["axdrive", "tree", "4242", "60"], 60)
        with mock.patch.object(kit, "drive", side_effect=late):
            with self.assertRaises(kit.ReadFailed) as failed:
                app.tree()
        self.assertEqual(failed.exception.status, 5)
        self.assertIn("no answer within 60 s", str(failed.exception))

    def test_a_wait_reads_again_after_a_read_that_outlasted_its_bound(self) -> None:
        import json
        import subprocess
        from unittest import mock
        import kit
        row = mock.Mock(driver=backends.OUTSIDE, comparison=None, driver_check=None, in_app_steps=[], measures=False, id="K21")
        app = kit.App(row, 4242)
        cell = node("0/1", "AXCell", "General")
        answers = [subprocess.TimeoutExpired(["axdrive", "tree", "4242", "60"], 60),
                   subprocess.CompletedProcess([], 0, json.dumps(cell) + "\n", "")]
        waiter = mock.Mock(spec=kit.Row)
        with mock.patch.object(kit, "drive", side_effect=answers) as drive:
            found = kit.Row.wait(waiter, "a row listed", lambda: [n for n in app.tree() if n["role"] == "AXCell"], 5, interval=0)
        self.assertEqual(found, [cell])
        self.assertEqual(drive.call_count, 2)

    def test_the_three_measurements_are_marked(self) -> None:
        import kit
        spec = kit.RowSpec("I5", "Idle wakeups", lambda t: None, notifications=False, unlocked=True)
        other = kit.RowSpec("B3", "Send text", lambda t: None, notifications=False, unlocked=True)
        self.assertEqual((spec.measures, other.measures), (True, False))


if __name__ == "__main__":
    unittest.main()
