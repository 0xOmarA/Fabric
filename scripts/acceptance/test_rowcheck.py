"""The check of the rows files' rule on signals (rowcheck.py): each forbidden way of signalling a process is found, the
allowed ones are not, and every rows file in this folder keeps the rule.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rowcheck.py
"""

from __future__ import annotations

import contextlib
import io
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import expected  # noqa: E402
import kit  # noqa: E402
import rowcheck  # noqa: E402
import run  # noqa: E402


def found(source: str) -> list:
    return rowcheck.violations(source, "rows_x.py")


class Forbidden(unittest.TestCase):
    def test_os_kill_and_killpg_are_found(self) -> None:
        self.assertEqual(len(found("import os\nos.kill(1, 9)\n")), 1)
        self.assertEqual(len(found("import os\nos.killpg(1, 9)\n")), 1)

    def test_an_alias_of_os_is_followed(self) -> None:
        self.assertEqual(len(found("import os as system\nsystem.kill(12, 9)\n")), 1)

    def test_importing_kill_from_os_or_pthread_kill_from_signal_is_found(self) -> None:
        self.assertEqual(len(found("from os import kill\n")), 1)
        self.assertEqual(len(found("from signal import pthread_kill\n")), 1)
        self.assertEqual(len(found("import signal\nsignal.pthread_kill(1, 9)\n")), 1)

    def test_kits_private_send_is_found_imported_or_used(self) -> None:
        self.assertEqual(len(found("from kit import Row, _send\n")), 1)
        self.assertEqual(len(found("import kit\nkit._send(12, 9)\n")), 1)

    def test_the_kill_programs_are_found_in_a_command_list_or_string(self) -> None:
        for source in ('subprocess.run(["/usr/bin/pkill", "-f", "Fabric"])\n', 'run(("killall", "Fabric"))\n',
                       'kit.run(["kill", "-9", "12"])\n', 'os.system("pkill -9 Fabric")\n',
                       'subprocess.check_output("killall Fabric", shell=True)\n'):
            self.assertEqual(len(found("import os, subprocess, kit\n" + source)), 1, source)


class Allowed(unittest.TestCase):
    def test_the_apps_own_calls_and_a_rows_own_child_process_are_allowed(self) -> None:
        source = ("def f(t, app, process):\n    app.kill()\n    app.freeze()\n    app.resume()\n"
                  "    process.kill()\n    process.terminate()\n    process.send_signal(15)\n")
        self.assertEqual(found(source), [])

    def test_words_about_kill_in_titles_and_notes_are_not_commands(self) -> None:
        source = ('@row("L1", "kill -9 during a send: the message is sent once after relaunch")\n'
                  'def l1(t):\n    t.note("the app ended after kill -9")\n')
        self.assertEqual(found(source), [])


class SearchSwitch(unittest.TestCase):
    """The search switch is the run's: a rows file that sets it is found, one that reads it is not."""

    def test_a_row_that_sets_the_switch_in_its_launch_or_on_kit_is_found(self) -> None:
        launch = 'app.launch(extra_env={"FABRIC_SUITE_SEARCH_ENGINE": "search-file"})\n'
        assigned = "import kit\nkit.SEARCH_ENGINE = 'blind-index'\n"
        self.assertEqual(len(rowcheck.violations(launch, "rows_x.py")), 1)
        self.assertIn("FABRIC_SUITE_SEARCH_ENGINE", rowcheck.violations(launch, "rows_x.py")[0])
        self.assertEqual(rowcheck.violations(assigned, "rows_y.py"), ["rows_y.py:2: sets kit.SEARCH_ENGINE, the search switch, "
                                                                      "which only the run sets (run.py --search-engine)"])

    def test_a_row_that_reads_the_switch_is_allowed(self) -> None:
        source = "import kit\nif kit.SEARCH_ENGINE == 'search-file':\n    wait = True\n"
        self.assertEqual(rowcheck.violations(source, "rows_z.py"), [])


class StaleFiles(unittest.TestCase):
    """The runner names a rows file develop deleted (left by `git checkout develop -- scripts/acceptance`, which never
    deletes a file) and leaves alone one develop never had or has again."""

    def stale(self, deleted: str, present: str, names: list) -> list:
        def git(command, **_: object):
            out = deleted if "log" in command else present
            return subprocess.CompletedProcess(command, 0, out, "")
        with mock.patch.object(kit, "run", git):
            return [p.name for p in run.stale_files([HERE / name for name in names])]

    def test_a_file_develop_deleted_is_stale(self) -> None:
        self.assertEqual(self.stale("scripts/acceptance/rows_old.py\n", "scripts/acceptance/rows_b.py\n",
                                    ["rows_b.py", "rows_old.py"]), ["rows_old.py"])

    def test_a_new_file_or_one_develop_has_again_is_not_stale(self) -> None:
        self.assertEqual(self.stale("scripts/acceptance/rows_f.py\n", "scripts/acceptance/rows_f.py\n",
                                    ["rows_f.py", "rows_new.py"]), [])

    def test_a_duplicate_row_names_both_files_and_the_fix(self) -> None:
        first, second = (lambda t: None), (lambda t: None)
        first.__module__, second.__module__ = "rows_b", "rows_f"
        with mock.patch.dict(kit.ROWS, clear=True):
            kit.row("Z1", "one")(first)
            with self.assertRaises(kit.SetupError) as raised:
                kit.row("Z1", "the same")(second)
        self.assertIn("rows_b.py and rows_f.py", str(raised.exception))
        self.assertIn("git checkout --no-overlay develop -- scripts/acceptance", str(raised.exception))


class RegisteredRows(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        # This checks the rules in every rows file before importing and registering any of them.
        run.load_rows()

    def test_interactive_sandbox_only_runs_by_request(self) -> None:
        self.assertEqual(set(kit.ROWS) - set(run.selected_rows([])), {"SLACK1"})
        self.assertEqual(run.selected_rows(["slack1", "B3"]), ["SLACK1", "B3"])

    def test_the_file_names_every_row_the_runner_has_with_a_known_result(self) -> None:
        named = expected.load()
        automated = set(run.selected_rows([]))
        self.assertEqual(automated - named.keys(), set(), "missing expected results")
        pending = {row for row, (_, note) in named.items() if note == "pending registration"}
        self.assertEqual(named.keys() - automated - pending, set(), "results without an automated row")

    def test_the_three_measurements_are_marked(self) -> None:
        self.assertEqual({key for key, spec in kit.ROWS.items() if spec.measures}, {"I1", "I4", "I5"})

    def test_l1_is_the_row_that_declares_fault_injection(self) -> None:
        self.assertEqual([key for key, spec in kit.ROWS.items() if spec.debug_only], ["L1"])


class ControlNames(unittest.TestCase):
    """A control is found by its title or its description (`kit.named`), never by one of the two alone."""

    def test_a_button_found_by_its_title_alone_is_found(self) -> None:
        self.assertEqual(len(found('x = [n for n in tree if n["role"] == "AXButton" and n.get("title") == "Save"]\n')), 1)
        self.assertEqual(len(found('x = [n for n in tree if n["role"] == "AXCheckBox" and n["title"] == "Share"]\n')), 1)

    def test_a_control_found_by_its_description_alone_or_its_start_is_found(self) -> None:
        self.assertEqual(len(found('x = [n for n in t if n["role"] == "AXPopUpButton" and n.get("description") == "A"]\n')), 1)
        self.assertEqual(len(found('x = [n for n in t if n["role"] == "AXLink" and (n.get("title") or "").startswith("V")]\n')),
                         1)

    def test_either_field_a_window_a_sheet_or_a_menu_item_is_allowed(self) -> None:
        self.assertEqual(found('x = [n for n in t if n["role"] == "AXButton" and kit.named(n, "Save")]\n'), [])
        self.assertEqual(found('x = [n for n in t if n["role"] == "AXButton" and "S" in (n.get("title"), n.get("description"))]\n'),
                         [])
        self.assertEqual(found('x = [n for n in t if n["role"] == "AXButton" and (n.get("title") or n.get("description")) == "M"]\n'),
                         [])
        self.assertEqual(found('x = [n for n in t if n["role"] == "AXWindow" and n.get("title") == "Settings"]\n'), [])
        self.assertEqual(found('x = [n for n in t if n["role"] == "AXMenuItem" and n.get("title", "").startswith("Add")]\n'),
                         [])

    def test_a_listed_exception_is_not_reported_and_says_why(self) -> None:
        source = 'x = [n for n in tree if n["role"] == "AXButton" and n.get("title") == "Continue"]\n'
        self.assertEqual(rowcheck.violations(source, "rows_a7.py"), [])
        self.assertTrue(all(reason for reason in rowcheck.SINGLE_FIELD_EXCEPTIONS.values()))


class ComingForward(unittest.TestCase):
    """A rows file never brings a process to the front itself; only notify.raise_app may, behind its gate."""

    def test_the_drivers_raise_in_a_rows_file_is_found(self) -> None:
        self.assertEqual(len(found('kit.run([str(kit.AXDRIVE), "raise", str(pid)])\n')), 1)
        self.assertEqual(len(found('app.ax("raise", "")\n')), 1)

    def test_notify_raise_app_and_words_about_raising_are_allowed(self) -> None:
        self.assertEqual(found('before = notify.raise_app(app.pid)\n'), [])
        self.assertEqual(found('t.note("the window was raised")\nraise Fail("x")\n'), [])


class DebugOnlyRows(unittest.TestCase):
    """A row that needs fault injection says so, and a release-configuration copy counts it as not applicable."""

    UNDECLARED = (
        "from kit import row\n"
        "@row(\"L9\", \"crash\", unlocked=True)\n"
        "def l9(t):\n"
        "    t.launch(extra_env={\"FABRIC_CRASH_POINTS\": \"send.afterFreezeBeforePut=terminate\"})\n")

    def test_a_row_using_fault_injection_without_declaring_it_is_found(self) -> None:
        found = rowcheck.violations(self.UNDECLARED, "rows_x.py")
        self.assertEqual(len(found), 1, found)
        self.assertIn("rows_x.py:4: row l9 uses fault injection (FABRIC_CRASH_POINTS) without", found[0])

    def test_a_row_that_declares_it_passes(self) -> None:
        declared = self.UNDECLARED.replace("unlocked=True)", "unlocked=True, debug_only=kit.FAULT_INJECTION)")
        self.assertEqual(rowcheck.violations("import kit\n" + declared, "rows_x.py"), [])
        empty = self.UNDECLARED.replace("unlocked=True)", "unlocked=True, debug_only=\"\")")
        self.assertEqual(len(rowcheck.violations(empty, "rows_x.py")), 1)

    def test_fault_injection_named_outside_a_row_is_found(self) -> None:
        helper = "ENV = {\"FABRIC_CRASH_POINTS\": \"x=terminate\"}\n"
        found = rowcheck.violations(helper, "rows_x.py")
        self.assertEqual(len(found), 1, found)
        self.assertIn("named outside a row", found[0])

    def test_a_debug_only_row_is_not_applicable_on_a_release_copy_and_starts_nothing(self) -> None:
        spec = kit.RowSpec("L9", "crash", lambda t: None, False, True, debug_only=kit.FAULT_INJECTION)
        plain = kit.RowSpec("L8", "plain", lambda t: None, False, True)
        printed = io.StringIO()
        with mock.patch.object(kit, "screen_locked", side_effect=AssertionError("the row started")), \
                contextlib.redirect_stdout(printed):
            result = run.run_row(types.SimpleNamespace(number=97), spec, {}, False, False, configuration="release")
            with self.assertRaises(AssertionError):
                run.run_row(types.SimpleNamespace(number=97), spec, {}, False, False, configuration="debug")
            with self.assertRaises(AssertionError):
                run.run_row(types.SimpleNamespace(number=97), plain, {}, False, False, configuration="release")
        self.assertEqual(result, run.NOT_APPLICABLE + f"it needs {kit.FAULT_INJECTION}, and this copy is a release build")
        self.assertIn("N/A L9: it needs fault injection", printed.getvalue())

    def test_the_summary_counts_not_applicable_apart(self) -> None:
        line = run.summary({"A8": "pass", "L1": run.NOT_APPLICABLE + "it needs fault injection", "K7": "fail",
                            "A14": "skipped: the Mac was used"})
        self.assertEqual(line, "1 passed, 1 failed: K7, 1 skipped while locked: A14, 1 not applicable to this build: L1")


class StoredTranscriptPaths(unittest.TestCase):
    """The seventh rule: an act on a transcript element by a path read before the act is found, in the forms the rows
    had on 2026-11-17 (rows-that-act-by-a-stale-path.md); the act through kit.act_on_message, a query resolved at the
    act, and an element that is no message are not."""

    def flagged(self, source: str) -> list:
        return [line for line in found(source) if "path read before the act" in line]

    def test_a_cell_from_a_finder_then_pressed_by_its_path_is_found(self) -> None:
        self.assertEqual(len(self.flagged('cell = a16.message_cell(app, words)\napp.ax("action", f"path={cell[\'path\']}", show)\n')), 1)
        self.assertEqual(len(self.flagged('cell = message_cell(app, text)\napp.right_click(f"path={cell[\'path\']}")\n')), 1)

    def test_a_cell_looked_up_by_its_role_and_waited_for_is_found(self) -> None:
        source = ('cell = t.wait("x", lambda: next((n for n in app.tree() if n["role"] == "AXCell" and text in n["description"]), None), 20)\n'
                  'app.ax("action", f"path={cell[\'path\']}", REACT)\n')
        self.assertEqual(len(self.flagged(source)), 1)

    def test_a_row_picked_by_its_place_among_the_cells_is_found(self) -> None:
        source = ('cells = [n for n in nodes if n["role"] == "AXCell" and ", " in n["description"]]\n'
                  'location = cells[after - 2] if after >= 2 else None\n'
                  'app.ax("action", f"path={location[\'path\']}", open_maps, check=False)\n')
        self.assertEqual(len(self.flagged(source)), 1)

    def test_a_part_inside_a_cell_is_found(self) -> None:
        source = ('cell = message_cell(app, text)\n'
                  'buttons = [n for n in app.tree() if n["path"].startswith(cell["path"] + "/") and n["role"] == "AXButton"]\n'
                  'app.click(f"path={buttons[0][\'path\']}")\n')
        self.assertEqual(len(self.flagged(source)), 1)

    def test_a_list_of_failed_cells_walked_and_deleted_is_found(self) -> None:
        source = ('def failed_cells(app, prefix):\n'
                  '    return [n for n in app.tree() if n["role"] == "AXCell" and prefix in n["description"]]\n'
                  'def clean(app):\n'
                  '    for target in failed_cells(app, "x"):\n'
                  '        app.ax("action", f"path={target[\'path\']}", delete, check=False)\n')
        self.assertEqual(len(self.flagged(source)), 1)

    def test_an_element_handed_to_a_function_of_the_file_is_followed(self) -> None:
        source = ('def perform(app, node):\n'
                  '    app.ax("action", f"path={node[\'path\']}", "AXPress")\n'
                  'def b(app):\n'
                  '    perform(app, message_row(app, "hi"))\n')
        self.assertEqual(len(self.flagged(source)), 1)

    def test_a_finder_handed_to_a_function_and_called_there_is_followed(self) -> None:
        source = ('def show_menu_on(app, find):\n'
                  '    found = find()\n'
                  '    return app.ax("action", f"path={found[\'path\']}", "AXShowMenu")\n'
                  'def b(app):\n'
                  '    show_menu_on(app, message_cell)\n')
        self.assertEqual(len(self.flagged(source)), 1)

    def test_a_link_from_a_nested_finder_of_the_messages_table_is_found(self) -> None:
        source = ('def b7(app):\n'
                  '    def link_element():\n'
                  '        tree = app.tree()\n'
                  '        table = next((n for n in tree if n["role"] == "AXTable" and n.get("description") == "Messages"), None)\n'
                  '        cell = next((n for n in tree if n["path"].startswith(table["path"] + "/")), None)\n'
                  '        return next((n for n in tree if n["path"].startswith(cell["path"] + "/") and n["role"] == "AXLink"), None)\n'
                  '    link = t.wait("the link", link_element, 30)\n'
                  '    app.press(f"path={link[\'path\']}")\n')
        self.assertEqual(len(self.flagged(source)), 1)

    def test_the_act_through_the_kit_is_allowed(self) -> None:
        source = ('cell = message_cell(app, text)\n'
                  'kit.act_on_message(app, "x", lambda: message_cell(app, text), lambda query, cell: app.press(query),\n'
                  '                   last_seen=cell["path"])\n'
                  'kit.act_on_message(app, "y", lambda: message_cell(app, text),\n'
                  '                   lambda query, node: app.ax("action", query, custom_action(node, "Try Again")))\n')
        self.assertEqual(self.flagged(source), [])

    def test_a_query_resolved_at_the_act_is_allowed(self) -> None:
        source = ('table = messages_table(app)\n'
                  'app.press(f"role=AXCell;label={text};within={table}")\n')
        self.assertEqual(self.flagged(source), [])

    def test_elements_that_are_no_message_are_allowed(self) -> None:
        # A sheet's button, a list's row among other roles, words a finder confirmed, and a cell said to be no message.
        self.assertEqual(self.flagged('save = app.find(role="AXButton", exact="Save")\napp.press(f"path={save[\'path\']}")\n'), [])
        self.assertEqual(self.flagged('add = next(n for n in app.tree() if n["role"] in ("AXCell", "AXButton"))\n'
                                      'app.ax("press", f"path={add[\'path\']}")\n'), [])
        self.assertEqual(self.flagged('last = next((w for w in (a, b) if message_cell(app, w)), b)\n'
                                      'app.press(f"path={last}")\n'), [])
        self.assertEqual(self.flagged('cell = t.wait("x", lambda: next(n for n in app.tree() if n["role"] == "AXCell"), 20)\n'
                                      'app.select(f"path={cell[\'path\']}")  # not a message: the conversation list\n'), [])


class CommandLine(unittest.TestCase):
    """`python3 rowcheck.py` checks the rows files and fails on a finding (until 2026-11-18 it checked nothing)."""

    STALE_ACT = (
        "import kit\n"
        "def go(app):\n"
        "    cell = next(n for n in app.tree() if n[\"role\"] == \"AXCell\")\n"
        "    app.press(f\"path={cell['path']}\")\n")

    def run_on(self, *places: str) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, "-I", "-B", str(HERE / "rowcheck.py"), *places], capture_output=True,
                              text=True, timeout=120)

    def test_a_forbidden_act_in_a_scratch_rows_file_exits_non_zero_and_is_named(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / "rows_scratch.py").write_text(self.STALE_ACT)
            (Path(folder) / "rows_signal.py").write_text("import os\nos.kill(1, 9)\n")
            result = self.run_on(folder)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("rows_scratch.py:4", result.stdout)
        self.assertIn("rows_signal.py:2", result.stdout)

    def test_a_clean_folder_exits_zero(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / "rows_clean.py").write_text("import kit\n")
            result = self.run_on(folder)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_with_no_argument_it_checks_its_own_folder(self) -> None:
        result = self.run_on()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertRegex(result.stdout, r"rowcheck: \d{2,} rows file\(s\), no finding")


if __name__ == "__main__":
    unittest.main()
