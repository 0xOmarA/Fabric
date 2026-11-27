"""Steps of the runner that met a passing moment as a failure: an action that met no window while a page of the
window gave way to the next (`App.ax`, ACTION_WINDOW_WAIT), a press or a select whose target was not there yet or
whose call the busy app did not answer in time (`App.act_waiting`, TARGET_WAIT), and a derived copy of the app that bundle.sh refused to sign,
which a later run took for a copy of the same build (`derive_identity`); and the commit a row quotes for its copy
(`built_from`), taken only from the record of the copy's own build. The driver and bundle.sh are stand-ins here:
`kit.drive` (the outside driver) and `kit.run` (bundle.sh) answer with the statuses a check gives them.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_steps.py
"""

from __future__ import annotations

import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import backends  # noqa: E402
import kit  # noqa: E402


class ActionWaits(unittest.TestCase):
    """An outside-driver App whose driver calls answer with the statuses each check lists."""

    def setUp(self) -> None:
        self.calls: list = []
        self.queries: list = []
        self.settings: list = []
        self.answers: list = []
        self.locked = False
        row = types.SimpleNamespace(driver=backends.OUTSIDE, id="R1", measures=False, driver_check=None, comparison=None)
        self.app = kit.App(row, 4242)
        for patch in (mock.patch.object(kit, "drive", self.driver), mock.patch.object(kit, "windows_unreachable", lambda: self.locked),
                      mock.patch.object(kit, "alive", lambda pid: True), mock.patch.object(kit.time, "sleep", lambda s: None)):
            patch.start()
            self.addCleanup(patch.stop)

    def driver(self, argv: list, overrides: object = None, timeout: float = 60, check: bool = False) -> subprocess.CompletedProcess:
        command = argv
        self.calls.append(argv[0])
        self.queries.append(argv[2] if len(argv) > 2 else "")
        self.settings.append(dict(overrides or {}))
        status = self.answers.pop(0) if len(self.answers) > 1 else self.answers[0]
        if status == "not taken":
            return subprocess.CompletedProcess(command, 4, "", "select did not take: AXError 0; the row is place 1 of 3; the table holds places 2")
        said = {2: "no windows", 3: f"no element matches {argv[2] if len(argv) > 2 else ''}",
                5: "the app did not answer Accessibility within 5 s", 6: "press refused: not enabled",
                8: "the app did not answer the press of role=AXButton;exact=Continue within 10 s"}.get(status, "")
        return subprocess.CompletedProcess(command, status, "", said)

    def test_an_action_that_meets_no_window_waits_for_the_next_one(self) -> None:
        self.answers = [2, 2, 0]
        self.app.press("role=AXButton;exact=Continue")
        self.assertEqual(self.calls, ["press", "press", "press"])

    def test_an_action_that_never_gets_a_window_fails_after_the_wait(self) -> None:
        self.answers = [2]
        with mock.patch.object(kit, "ACTION_WINDOW_WAIT", 0.3):
            with self.assertRaises(kit.Fail) as failure:
                self.app.set("role=AXTextField", "alice")
        self.assertGreater(len(self.calls), 1)
        self.assertIn("no windows", str(failure.exception))

    def test_on_a_locked_screen_an_action_is_not_asked_again(self) -> None:
        self.answers = [2]
        self.locked = True
        with self.assertRaises(kit.Fail):
            self.app.press("role=AXButton;exact=Continue")
        self.assertEqual(self.calls, ["press"])

    def test_a_select_whose_cell_is_redrawn_asks_again_until_it_is_there(self) -> None:
        self.answers = [3, 3, 0]
        self.app.select("role=AXCell;label=Other room 3468")
        self.assertEqual(self.calls, ["select", "select", "select"])

    def test_a_select_whose_cell_never_comes_fails_naming_the_cell_and_the_wait(self) -> None:
        self.answers = [3]
        with mock.patch.object(kit, "TARGET_WAIT", 0.3):
            with self.assertRaises(kit.Fail) as failure:
                self.app.select("role=AXCell;label=Other room 3468")
        self.assertGreater(len(self.calls), 1)
        self.assertRegex(str(failure.exception), r"waited \d+\.\d s for the list to show Other room 3468 \(TARGET_WAIT 0\.3 s\)")
        self.assertIn("no element matches", str(failure.exception))

    def test_a_select_that_failed_another_way_is_not_asked_again(self) -> None:
        self.answers = [4, 0]
        with self.assertRaises(kit.Fail):
            self.app.select("role=AXCell;label=Other room 3468")
        self.assertEqual(self.calls, ["select"])

    def test_a_select_the_table_did_not_take_asks_again_until_it_holds_the_row(self) -> None:
        self.answers = ["not taken", "not taken", 0]
        self.app.select("role=AXCell;label=Unread room 9c78")
        self.assertEqual(self.calls, ["select", "select", "select"])

    def test_a_select_the_table_never_takes_fails_naming_the_wait_and_the_places(self) -> None:
        self.answers = ["not taken"]
        with mock.patch.object(kit, "TARGET_WAIT", 0.3):
            with self.assertRaises(kit.Fail) as failure:
                self.app.select("role=AXCell;label=Unread room 9c78")
        self.assertGreater(len(self.calls), 1)
        self.assertRegex(str(failure.exception), r"waited \d+\.\d s for the table to take Unread room 9c78 \(TARGET_WAIT 0\.3 s\)")
        self.assertIn("the table holds places 2", str(failure.exception))

    def test_a_press_the_busy_app_did_not_answer_is_not_sent_again(self) -> None:
        self.answers = [8, 0]
        with self.assertRaises(kit.Fail) as failure:
            self.app.press("role=AXButton;exact=Continue")
        self.assertEqual(self.calls, ["press"])
        self.assertIn("did not answer the press of role=AXButton;exact=Continue", str(failure.exception))

    def test_a_press_the_app_refuses_fails_at_once(self) -> None:
        self.answers = [6, 0]
        with self.assertRaises(kit.Fail):
            self.app.press("role=AXButton;exact=Continue")
        self.assertEqual(self.calls, ["press"])

    def test_a_press_whose_target_reads_go_unanswered_asks_until_the_wait_not_a_count(self) -> None:
        self.answers = [5, 5, 5, 5, 5, 0]
        self.app.press("role=AXButton;exact=Continue")
        self.assertEqual(self.calls, ["press"] * 6)

    def test_a_press_gives_the_app_the_stated_wait_to_answer(self) -> None:
        self.answers = [0]
        self.app.press("role=AXButton;exact=Continue")
        self.assertEqual(self.settings[0].get("AXDRIVE_ACTION_TIMEOUT"), f"{kit.TARGET_WAIT:g}")

    def test_a_press_found_again_meets_the_element_where_the_windows_list_it_now(self) -> None:
        self.answers = [3, 0]
        places = iter(["w1/0/0/0/0/0", "w0/0/0/0/0/0"])
        pressed = self.app.press_found("the suggestion “bob”", lambda: {"path": next(places)})
        self.assertEqual(self.queries, ["path=w1/0/0/0/0/0", "path=w0/0/0/0/0/0"])
        self.assertEqual(pressed["path"], "w0/0/0/0/0/0")

    def test_a_press_found_the_app_refuses_fails_at_once(self) -> None:
        self.answers = [6, 0]
        with self.assertRaises(kit.Fail) as failure:
            self.app.press_found("the suggestion “bob”", lambda: {"path": "w0/0/0/0/0/0"})
        self.assertEqual(self.calls, ["press"])
        self.assertIn("press refused", str(failure.exception))

    def test_a_press_found_whose_element_never_shows_fails_after_the_wait_unsent(self) -> None:
        self.answers = [0]
        with mock.patch.object(kit, "TARGET_WAIT", 0.3):
            with self.assertRaises(kit.Fail) as failure:
                self.app.press_found("the suggestion “bob”", lambda: None)
        self.assertEqual(self.calls, [])
        self.assertRegex(str(failure.exception), r"waited \d+\.\d s to press the suggestion “bob”")

    def test_a_read_that_meets_no_window_is_not_asked_again(self) -> None:
        self.answers = [2, 0]
        result = self.app.ax("tree", "60", check=False)
        self.assertEqual((result.returncode, self.calls), (2, ["tree"]))


class RefusedCopy(unittest.TestCase):
    """A shared bundle stand-in and a target folder in /private/tmp; bundle.sh answers as each check says."""

    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-steps-", dir="/private/tmp")))
        self.addCleanup(shutil.rmtree, self.base, True)
        self.source = self.base / "bundle" / "Fabric.app"
        agents = self.source / "Contents" / "Library" / "LaunchAgents"
        agents.mkdir(parents=True)
        with open(self.source / "Contents" / "Info.plist", "wb") as handle:
            plistlib.dump({"CFBundleIdentifier": "app.fabric.mac.acceptance.shared"}, handle)
        with open(agents / "app.fabric.mac.acceptance.shared.agent.plist", "wb") as handle:
            plistlib.dump({"Label": "app.fabric.mac.acceptance.shared.agent"}, handle)
        self.target = self.base / "bundle-app.fabric.mac.acceptance.7" / "Fabric.app"
        self.real_run = kit.run

    def derive(self, signs: bool) -> None:
        def run(command: list, **options: object) -> subprocess.CompletedProcess:
            if command[0].endswith("bundle.sh"):
                if not signs:
                    raise kit.SetupError("bundle.sh sign exited 1: a test copy that claims links or files")
                return subprocess.CompletedProcess(command, 0, "", "")
            return self.real_run(command, **options)

        with mock.patch.object(kit, "run", run):
            kit.derive_identity(self.source, self.target, "app.fabric.mac.acceptance.7")

    def test_a_copy_bundle_sh_refuses_is_removed_with_its_folder(self) -> None:
        with self.assertRaises(kit.SetupError):
            self.derive(signs=False)
        self.assertFalse(self.target.parent.exists())

    def test_a_signed_copy_stays_under_its_identifier(self) -> None:
        self.derive(signs=True)
        with open(self.target / "Contents" / "Info.plist", "rb") as handle:
            self.assertEqual(plistlib.load(handle)["CFBundleIdentifier"], "app.fabric.mac.acceptance.7")


class BuiltFrom(unittest.TestCase):
    """The commit a row quotes for its copy: the record `build_shared` writes beside the shared bundle, taken only when
    it belongs to the copy's own build."""

    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-built-", dir="/private/tmp")))
        self.addCleanup(shutil.rmtree, self.base, True)
        patch = mock.patch.object(kit, "WORK", self.base)
        patch.start()
        self.addCleanup(patch.stop)
        self.copy = self.base / "rows" / "Fabric.app"
        (self.copy / "Contents").mkdir(parents=True)
        with open(self.copy / "Contents" / "Info.plist", "wb") as handle:
            plistlib.dump({"FabricBuildID": "build-1"}, handle)
        (self.base / "bundle").mkdir()

    def record(self, **source: object) -> None:
        (self.base / "bundle" / kit.SOURCE_RECORD).write_text(json.dumps(source))

    def test_the_copy_s_own_build_names_its_commit_and_changes(self) -> None:
        self.record(commit="3b0df1f11", uncommitted=False, buildID="build-1")
        self.assertEqual(kit.built_from(self.copy), "commit 3b0df1f11")
        self.record(commit="3b0df1f11", uncommitted=True, buildID="build-1")
        self.assertEqual(kit.built_from(self.copy), "commit 3b0df1f11 with uncommitted changes to the app's sources")

    def test_another_build_s_record_or_none_is_an_unknown_commit(self) -> None:
        self.assertTrue(kit.built_from(self.copy).startswith("an unknown commit (the shared bundle was assembled before"))
        self.record(commit="3b0df1f11", uncommitted=False, buildID="build-2")
        self.assertTrue(kit.built_from(self.copy).startswith("an unknown commit (the recorded source belongs to another"))


if __name__ == "__main__":
    unittest.main()
