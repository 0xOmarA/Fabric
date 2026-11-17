"""The check of the rows files' rule on signals (rowcheck.py): each forbidden way of signalling a process is found, the
allowed ones are not, and every rows file in this folder keeps the rule.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rowcheck.py
"""

from __future__ import annotations

import contextlib
import io
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import rowcheck  # noqa: E402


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


class StaleFiles(unittest.TestCase):
    """The runner names a rows file develop deleted (left by `git checkout develop -- scripts/acceptance`, which never
    deletes a file) and leaves alone one develop never had or has again."""

    def stale(self, deleted: str, present: str, names: list) -> list:
        import subprocess
        from unittest import mock
        import kit
        import run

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
        import kit
        first, second = (lambda t: None), (lambda t: None)
        first.__module__, second.__module__ = "rows_b", "rows_f"
        saved = dict(kit.ROWS)
        try:
            kit.ROWS.clear()
            kit.row("Z1", "one")(first)
            with self.assertRaises(kit.SetupError) as raised:
                kit.row("Z1", "the same")(second)
        finally:
            kit.ROWS.clear()
            kit.ROWS.update(saved)
        self.assertIn("rows_b.py and rows_f.py", str(raised.exception))
        self.assertIn("git checkout --no-overlay develop -- scripts/acceptance", str(raised.exception))


class RowsFiles(unittest.TestCase):
    def test_every_rows_file_keeps_the_rule(self) -> None:
        files = sorted(HERE.glob("rows_*.py"))
        self.assertTrue(files)
        broken = [line for path in files for line in rowcheck.check_file(path)]
        self.assertEqual(broken, [])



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
        import kit
        import run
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
        import run
        line = run.summary({"A8": "pass", "L1": run.NOT_APPLICABLE + "it needs fault injection", "K7": "fail",
                            "A14": "skipped: the Mac was used"})
        self.assertEqual(line, "1 passed, 1 failed: K7, 1 skipped while locked: A14, 1 not applicable to this build: L1")

    def test_l1_is_the_row_that_declares_fault_injection(self) -> None:
        import kit
        import run
        run.load_rows()
        self.assertEqual(sorted(r for r, spec in kit.ROWS.items() if spec.debug_only), ["L1"])

if __name__ == "__main__":
    unittest.main()
