"""The check of the rows files' rule on signals (rowcheck.py): each forbidden way of signalling a process is found, the
allowed ones are not, and every rows file in this folder keeps the rule.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rowcheck.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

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


if __name__ == "__main__":
    unittest.main()
