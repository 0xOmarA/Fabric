"""The gate in one command (`gate.py`): it reads the plan's groups in order, stops at the first row whose output names
the system's password list, calls each row as the lead does and never with --may-come-forward, and reports one line
per row and the owner's reports as "shown" or "not shown".

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_gate.py
"""

from __future__ import annotations

import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import gate  # noqa: E402
import kit  # noqa: E402

PLAN = """# header
## 0. Seven repairs no run has proven yet, one command each
K11   scripts/acceptance.sh --only K11 --keep       # the Photo Save cause

## FIRST. Before everything, alone: K11's password part
#   FABRIC_PARTS="K11:Create Identity" scripts/acceptance.sh --only K11
K11   | -                                            | -          | PART: Create Identity                          | K11's password part alone

## 1. The owner's reports: 2 rows
#   scripts/acceptance.sh --only K13 B30
K13   | -                                            | -          | OWNER: the rail tile                           | The rail's active tile
B30   | -                                            | -          | OWNER: the send flicker                        | A send redraws no other message

## 2. The basic path: 1 rows
A1    | -                                            | -          | -                                              | First launch shows sign-in

## 4. Rows with a part that needs the front: 1 rows
K11   | FRONT: each part's second real click         | -          | -                                              | A first click from another app

## 5. Rows that need the notification permission: 1 rows
E1    | FRONT: its banner part brings the copy forward | PERMISSION | -                                            | App open: a banner

## LAST. Run after everything else
A14   | -                                            | -          | -                                              | After Quit the Dock shows Fabric as not running
"""


class PlanTests(unittest.TestCase):
    def test_the_groups_are_read_in_order_with_their_marks(self) -> None:
        rows = gate.read_plan(PLAN)[1:-1]
        self.assertEqual([r.row for r in rows], ["K13", "B30", "A1", "K11", "E1"])
        self.assertEqual([r.owner for r in rows], [True, True, False, False, False])
        self.assertTrue(rows[3].front and not rows[3].permission)
        self.assertTrue(rows[4].permission and rows[4].front)
        self.assertEqual(rows[0].group, 1)

    def test_k11s_password_part_runs_first_alone_and_k11_whole_later(self) -> None:
        rows = gate.read_plan(PLAN)
        self.assertEqual(rows[0].key, "K11 (Create Identity alone)")
        self.assertEqual(rows[0].group, gate.FIRST)
        self.assertEqual(rows[0].environment(), {"FABRIC_PARTS": "K11:Create Identity"})
        whole = [r for r in rows if r.row == "K11" and r.part is None]
        self.assertEqual(len(whole), 1)
        self.assertEqual(whole[0].environment(), {})

    def test_the_last_group_runs_after_every_other(self) -> None:
        rows = gate.read_plan(PLAN)
        self.assertEqual((rows[-1].row, rows[-1].group), ("A14", gate.LAST))

    def test_the_plan_runs_a14_last(self) -> None:
        rows = gate.read_plan(gate.PLAN.read_text())
        self.assertEqual([r.row for r in rows if r.group == gate.LAST], ["A14"])
        self.assertEqual(rows[-1].row, "A14")

    def test_group_zeros_one_off_commands_are_not_rows_of_the_run(self) -> None:
        self.assertEqual([r.key for r in gate.read_plan(PLAN)].count("K11"), 1)


class StopTests(unittest.TestCase):
    def test_the_kits_stop_line_and_the_lists_own_names_stop_the_run(self) -> None:
        guard = ["  !! A SYSTEM AUTOFILL LIST IS UP BESIDE THE COPY: nothing was pressed (axdrive tree read …)\n",
                 "FAIL K11 (40.0 s, screen unlocked, timer frames, outside driver)\n"]
        self.assertEqual(gate.scan(guard, "K11")[0], "FAIL")
        self.assertIsNotNone(gate.scan(guard, "K11")[1])
        names = ["  - [Allow] FAILED: … (sheet shows: Enter your password; window: “Auto-Complete 2 Results” | …)\n"]
        self.assertIsNotNone(gate.scan(names, "K11")[1])

    def test_a_row_that_never_meets_the_list_does_not_stop_it(self) -> None:
        clean = ["K13  The rail's active tile …\n", "  - the password page shows\n",
                 "PASS K13 (30.1 s, screen unlocked, timer frames, outside driver)\n"]
        self.assertEqual(gate.scan(clean, "K13"), ("PASS", None))

    def test_an_all_clear_never_stops_the_run_even_one_that_names_the_lists_texts(self) -> None:
        # The line K11 printed on the gate's first run (2026-11-17 20:15), which stopped it, and the all-clear since.
        old = ["  - the copy's window tree holds no text starting “Auto-Complete”, “1Password” or “Passwords…” (none)\n",
               "FAIL K11 (61.2 s, screen unlocked, timer frames, outside driver)\n"]
        new = [f"  - {kit.AUTOFILL_CLEAR}\n", "FAIL K11 (61.2 s, screen unlocked, timer frames, outside driver)\n"]
        self.assertEqual(gate.scan(old, "K11"), ("FAIL", None))
        self.assertEqual(gate.scan(new, "K11"), ("FAIL", None))

    def test_the_kits_refusal_and_a_read_of_the_lists_elements_stop_the_run(self) -> None:
        refusal = ["  - [Create Identity] FAILED: the system's AutoFill list is up in the copy's window tree while the "
                   "password sheet is up: ['Auto-Complete 2 Results', '1Password…', 'Passwords…']; nothing in it was "
                   "touched.\n"]
        self.assertIsNotNone(gate.scan(refusal, "K11")[1])
        element = ["  - the sheet's window reads ['Enter your password', '1Password…']\n"]
        self.assertIsNotNone(gate.scan(element, "K11")[1])

    def test_the_gates_texts_are_the_kits(self) -> None:
        self.assertIn(gate.AUTOFILL_STOP, kit.AUTOFILL_STOP)
        self.assertEqual(gate.AUTOFILL_CLEAR, kit.AUTOFILL_CLEAR)
        self.assertFalse(any(name in kit.AUTOFILL_CLEAR for name in kit.AUTOFILL_NAMES))

    def test_another_rows_result_is_not_this_rows(self) -> None:
        self.assertEqual(gate.scan(["PASS K1 (1.0 s)\n"], "K13"), (None, None))


class CommandTests(unittest.TestCase):
    def test_a_row_runs_as_the_lead_runs_it_and_never_with_the_front_flag(self) -> None:
        first = gate.command("K11", 9, True, False)
        later = gate.command("K11", 9, False, True)
        self.assertEqual(first[1:], ["--only", "K11", "--instance", "9"])
        self.assertEqual(later[1:], ["--only", "K11", "--instance", "9", "--no-build", "--keep"])
        self.assertNotIn("--may-come-forward", first + later)

    def test_a_failed_bundle_build_never_runs_b43_on_the_previous_bundle(self) -> None:
        plan = """## FIRST. K11's password part
K11 | - | - | PART: Create Identity | K11 alone
## 1. The sidebar count
B43 | - | - | OWNER: the unread count | Reading clears the count
"""
        with tempfile.TemporaryDirectory() as scratch:
            directory = Path(scratch)
            plan_file = directory / "plan.txt"
            plan_file.write_text(plan)
            runner = directory / "acceptance.sh"
            runner.write_text(
                '#!/bin/sh\n'
                'if [ "$2" = K11 ]; then\n'
                '    echo "setup failed: bundle.sh: the icon step failed"\n'
                '    exit 2\n'
                'fi\n'
                'echo "FAIL B43 (ran on the previous bundle)"\n'
                'exit 1\n'
            )
            runner.chmod(0o700)
            output = StringIO()
            with mock.patch.object(gate, "PLAN", plan_file), mock.patch.object(gate, "ACCEPTANCE", runner), \
                 mock.patch.object(gate, "runner_rows", return_value={"K11", "B43"}), redirect_stdout(output):
                self.assertEqual(gate.main(["--instance", "23"]), 1)
            self.assertNotIn("--only B43", output.getvalue())
            self.assertIn("did not set up the bundle (exit 2)", output.getvalue())


class ReportTests(unittest.TestCase):
    def test_one_line_per_row_with_the_expectation_and_the_owners_reports_alone(self) -> None:
        rows = gate.read_plan(PLAN)[1:]
        wanted = {"K13": ("PASS", ""), "B30": ("FAILS-FOR-THE-APP", ""), "A1": ("PASS", ""), "K11": ("NOT-RUN", "")}
        lines = gate.report(rows, {"K13": "PASS", "B30": "PASS", "A1": "FAIL", "K11": "SKIP"}, wanted)
        table = {line.split()[0]: line for line in lines if line[:1].isalpha() and not line.startswith(("shown", "not"))}
        self.assertIn("as expected", table["K13"])
        self.assertIn("SURPRISE (expected FAILS-FOR-THE-APP)", table["B30"])
        self.assertIn("SURPRISE (expected PASS)", table["A1"])
        self.assertIn("NOT RUN", table["K11"])
        self.assertIn("owner: the rail kept a tile lit", table["K13"])
        owners = lines[lines.index("== the owner's reports") + 1:]
        self.assertEqual(owners, [f"shown: {gate.OWNER_REPORTS['K13']}", f"shown: {gate.OWNER_REPORTS['B30']}"])

    def test_a_row_not_on_the_branch_is_not_shown(self) -> None:
        rows = gate.read_plan(PLAN)
        lines = gate.report(rows, {"B30": None}, {}, absent=["B30"])
        self.assertTrue(any(line.startswith("B30") and "NOT ON THIS BRANCH" in line for line in lines))
        self.assertIn(f"not shown: {gate.OWNER_REPORTS['B30']}", lines)


if __name__ == "__main__":
    unittest.main()
