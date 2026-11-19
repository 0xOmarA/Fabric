"""Every launch of a test copy passes AutoFill off as real launch arguments, from one file all launchers read
(`scripts/suite-launch-arguments`): the runner's launch of a copy and of its self-tests, the system suite's AppBundleRig and
the XCUI tests. A launcher of a copy that does not read that file fails here, found by what it launches with: the
outside driver's `launch` in the runner's Python, `NSWorkspace.openApplication(at:` and `XCUIApplication.launchArguments`
in the Swift tests. And the runner's AutoFill check: a copy's window tree with the system's AutoFill list in it (row K11 on
2026-11-17: "Auto-Complete 2 Results | 1Password… | Passwords…") fails the row, and K11 makes it the first check of its
password part. Commands are caught, never run.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_suite_launch_arguments.py
"""

from __future__ import annotations

import re
import sys
import tempfile
import types
import unittest
from pathlib import Path
from typing import List
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent.parent
AUTOFILL_OFF = ["-NSAutoFillHeuristicsEnabled", "NO", "-NSAutoFillPanelEnabled", "NO", "-NSAutoFillSystemInsertMenuEnabled", "NO"]

# Launchers that start something other than a test copy of Fabric, each with its reason.
NOT_COPIES = {
    "scripts/acceptance/click_probe.py": "launches the click probe, an app of its own with stock AppKit controls",
    "Tests/Platform/Glass/GlassShellLaunchTests.swift": "launches the platform suite's probe executable, not Fabric's app",
    "Tests/Platform/Glass/GlassShellChecks.swift": "launches the platform suite's probe executable, not Fabric's app",
    "Tests/FabricPlatformTests/Launch/LaunchAndRegistrationTests.swift": "launches the platform suite's probe executable, not Fabric's app",
}


def argument_pairs(command: List[str]) -> List[str]:
    """The `--arg` values of a driver command, in order."""
    return [command[i + 1] for i, part in enumerate(command) if part == "--arg"]


def contains_in_order(values: List[str], wanted: List[str]) -> bool:
    """Whether `wanted` stands in `values` as one run."""
    return any(values[i:i + len(wanted)] == wanted for i in range(len(values) - len(wanted) + 1))


class SuiteLaunchArgumentsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.base = Path(tempfile.mkdtemp(prefix="suite-launch-"))

    def row(self) -> "kit.Row":
        row = kit.Row.__new__(kit.Row)
        row.root = self.base / "root"
        row.keychain_run = "acceptance-7-check"
        row.instance = types.SimpleNamespace(label="app.fabric.acceptance.7.agent", launchd=None)
        row.driver = None
        row.place = object()
        row.background = object()
        row.frames = "timer"
        row.hidden = True
        row.bundle = self.base / "Fabric.app"
        row.folder = self.base
        row.uses_place = False
        return row

    def caught(self, call) -> List[str]:
        """The driver command `call(row)` would run (caught, never run)."""
        commands: list = []

        def catch(command: list, **_: object) -> None:
            commands.append(command)
            raise RuntimeError("caught")

        with mock.patch.object(kit, "run", side_effect=catch), mock.patch.object(kit.Row, "refuse_unless_contained", return_value=None):
            with self.assertRaises(RuntimeError):
                call(self.row())
        return commands[0]

    def test_the_file_turns_the_three_autofill_defaults_off(self) -> None:
        self.assertEqual(kit.suite_launch_arguments(), AUTOFILL_OFF)

    def test_a_copys_launch_passes_them_before_the_rows_own_arguments(self) -> None:
        values = argument_pairs(self.caught(lambda row: row.launch(arguments=["-AppleInterfaceStyle", "Dark"])))
        self.assertTrue(contains_in_order(values, AUTOFILL_OFF), values)
        self.assertEqual(values[-2:], ["-AppleInterfaceStyle", "Dark"])

    def test_a_copy_launched_without_its_agent_passes_them_too(self) -> None:
        values = argument_pairs(self.caught(lambda row: row.launch(agent=False)))
        self.assertTrue(contains_in_order(values, AUTOFILL_OFF), values)

    def test_a_self_test_launch_passes_them(self) -> None:
        values = argument_pairs(self.caught(lambda row: row.self_test("webrtc")))
        self.assertTrue(contains_in_order(values, AUTOFILL_OFF), values)

    def test_a_row_that_turns_them_off_on_purpose_launches_without_them(self) -> None:
        def launch(row: "kit.Row") -> None:
            with mock.patch.object(kit.Row, "note", return_value=None):
                row.without_suite_arguments("a test")
            row.launch()

        values = argument_pairs(self.caught(launch))
        self.assertFalse(any(value in AUTOFILL_OFF[::2] for value in values), values)

    def test_k11_reads_its_mode_before_it_sets_anything_up(self) -> None:
        source = (ROOT / "scripts" / "acceptance" / "rows_reach_others.py").read_text()
        body = source[source.index("def k11(t: Row) -> None:"):]
        mode = body.index('os.environ.get("FABRIC_K11_LAUNCH_ARGUMENTS") == "off"')
        self.assertLess(mode, body.index("t.without_suite_arguments("))
        self.assertLess(body.index("t.without_suite_arguments("), body.index("t.server()"))
        self.assertLess(body.index("t.server()"), body.index("t.launch("))

    def test_every_launch_path_leaves_appkit_nothing_to_open(self) -> None:
        paths = {
            "with its agent": lambda row: row.launch(),
            "without its agent": lambda row: row.launch(agent=False),
            "without its agent, with the row's own pair": lambda row: row.launch(agent=False, arguments=["-AppleInterfaceStyle", "Dark"]),
            "a self-test": lambda row: row.self_test("webrtc"),
        }
        for name, call in paths.items():
            values = argument_pairs(self.caught(call))
            self.assertEqual(kit.appkit_strays(values), [], f"{name}: {values}")
            self.assertTrue(contains_in_order(values, AUTOFILL_OFF), f"{name}: {values}")
        values = argument_pairs(self.caught(lambda row: row.launch(agent=False)))
        self.assertEqual(values[-1], "--no-agent-registration")

    def test_the_order_of_1841_leaves_no_as_a_file_and_is_refused(self) -> None:
        self.assertEqual(kit.appkit_strays(["--no-agent-registration"] + AUTOFILL_OFF), ["NO"])
        with self.assertRaises(kit.SetupError) as refused:
            kit.copy_launch_arguments(AUTOFILL_OFF, ["--no-agent-registration", "-AppleInterfaceStyle", "Dark"], [])
        self.assertIn("'Dark'", str(refused.exception))

    def test_a_flag_that_takes_no_value_goes_last_and_only_a_known_one(self) -> None:
        self.assertEqual(kit.copy_launch_arguments(AUTOFILL_OFF, ["-AppleInterfaceStyle", "Dark"], ["--no-agent-registration"])[-3:],
                         ["-AppleInterfaceStyle", "Dark", "--no-agent-registration"])
        with self.assertRaises(kit.SetupError):
            kit.copy_launch_arguments(AUTOFILL_OFF, [], ["--self-test"])

    def test_every_launcher_of_a_copy_reads_the_one_file(self) -> None:
        missing = []
        for path in sorted((ROOT / "scripts").rglob("*.py")):
            relative = str(path.relative_to(ROOT))
            text = path.read_text()
            if path.name.startswith("test_") or relative in NOT_COPIES:
                continue
            if re.search(r'AXDRIVE\)?\s*,\s*"launch"', text) and "suite_launch_arguments()" not in text:
                missing.append(relative)
        for path in sorted((ROOT / "Tests").rglob("*.swift")):
            relative = str(path.relative_to(ROOT))
            if relative.startswith("Tests/FabricToolingTests/Fixtures/") or relative in NOT_COPIES:
                continue
            text = path.read_text()
            if re.search(r"openApplication\(at:|\.launchArguments\s*=", text) and "suite-launch-arguments" not in text:
                missing.append(relative)
        self.assertEqual(missing, [], "a launcher of a test copy that does not pass scripts/suite-launch-arguments")

    def test_the_autofill_list_in_a_copys_tree_fails_the_row_and_nothing_else_does(self) -> None:
        listed = [{"role": "AXGroup", "description": "Auto-Complete 2 Results"}, {"role": "AXButton", "title": "1Password…"},
                  {"role": "AXButton", "title": "Passwords…"}]
        plain = [{"role": "AXButton", "title": "Continue"}, {"role": "AXStaticText", "value": "Enter your password to continue."}]
        app = types.SimpleNamespace(tree=lambda: plain + listed)
        quiet = types.SimpleNamespace(tree=lambda: plain)
        self.assertEqual(kit.autofill_texts(plain + listed), ["Auto-Complete 2 Results", "1Password…", "Passwords…"])
        with self.assertRaises(kit.Fail) as raised:
            kit.refuse_autofill(app, "while the password sheet is up")
        self.assertIn("Auto-Complete 2 Results", str(raised.exception))
        kit.refuse_autofill(quiet, "while the password sheet is up")

    def test_k11s_password_part_checks_for_the_list_first(self) -> None:
        source = (ROOT / "scripts" / "acceptance" / "rows_reach_others.py").read_text()
        body = source[source.index("        def settled() -> Optional[dict]:"):]
        first = body.index("secure_field(app)")
        check = body.index('kit.refuse_autofill(app, "while the password sheet is up")')
        self.assertLess(first, check)
        for later in ("master_key(alice)", "nearest_button(", "app.set(", "a5.press_any("):
            self.assertLess(check, body.index(later), later)


if __name__ == "__main__":
    unittest.main()
