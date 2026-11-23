"""The test copy never takes the front from the person at this Mac unless the run allows it (`notify.raise_app`,
`notify.forward_refusal`): without --may-come-forward nothing is raised, and with it only after ten minutes without
input, or at once while the lead's marker `kit.OWNER_AWAY` says the owner is away. On 2026-11-17 rows K11 and G2 were
written to raise the copy after two minutes without input, while the owner was at the Mac.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_kit_forward.py
"""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any, List
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402
import notify  # noqa: E402


class Ran:
    """Stands in for kit.run: records every command and answers like a driver that printed nothing."""

    def __init__(self) -> None:
        self.commands: List[List[str]] = []

    def __call__(self, command: List[str], **_: Any) -> Any:
        self.commands.append([str(c) for c in command])
        return mock.Mock(stdout="0\n", stderr="", returncode=0)

    def raised(self) -> bool:
        return any("raise" in c for c in self.commands)


class ForwardGateTests(unittest.TestCase):
    def setUp(self) -> None:
        # The marker's place in a scratch folder of the test's own: absent unless a test writes it, whatever this Mac has.
        self.scratch = tempfile.TemporaryDirectory()
        self.marker = Path(self.scratch.name) / "owner-away"
        patcher = mock.patch.object(kit, "OWNER_AWAY", self.marker)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.addCleanup(self.scratch.cleanup)

    def tearDown(self) -> None:
        kit.MAY_COME_FORWARD = False

    def test_without_the_flag_nothing_is_raised_and_the_step_counts_as_not_run(self) -> None:
        ran = Ran()
        with mock.patch.object(kit, "run", ran), mock.patch.object(notify, "idle_seconds", return_value=3600.0):
            with self.assertRaises(kit.MayNotComeForward) as refused:
                notify.raise_app(4242)
        self.assertFalse(ran.raised())
        self.assertIn("NOT RUN", str(refused.exception))
        self.assertTrue(issubclass(kit.MayNotComeForward, kit.Skip))

    def test_with_the_flag_a_recently_used_mac_is_not_raised_over(self) -> None:
        kit.MAY_COME_FORWARD = True
        ran = Ran()
        with mock.patch.object(kit, "run", ran), mock.patch.object(notify, "idle_seconds", return_value=540.0):
            with self.assertRaises(kit.MayNotComeForward):
                notify.raise_app(4242)
        self.assertFalse(ran.raised())

    def test_with_the_flag_and_ten_minutes_idle_the_copy_comes_forward(self) -> None:
        kit.MAY_COME_FORWARD = True
        ran = Ran()
        with mock.patch.object(kit, "run", ran), mock.patch.object(notify, "idle_seconds", return_value=601.0):
            notify.raise_app(4242)
        self.assertTrue(any(c[-2:] == ["raise", "4242"] for c in ran.commands))

    def test_with_the_flag_and_the_owner_away_marker_a_busy_mac_is_raised_over(self) -> None:
        kit.MAY_COME_FORWARD = True
        self.marker.write_text("away\n")
        ran = Ran()
        with mock.patch.object(kit, "run", ran), mock.patch.object(notify, "idle_seconds", return_value=3.0):
            notify.raise_app(4242)
        self.assertTrue(any(c[-2:] == ["raise", "4242"] for c in ran.commands))

    def test_the_owner_away_marker_never_opens_a_run_without_the_flag(self) -> None:
        self.marker.write_text("away\n")
        ran = Ran()
        with mock.patch.object(kit, "run", ran), mock.patch.object(notify, "idle_seconds", return_value=3600.0):
            with self.assertRaises(kit.MayNotComeForward):
                notify.raise_app(4242)
        self.assertFalse(ran.raised())

    def test_a_refusal_for_a_recently_used_mac_names_the_marker(self) -> None:
        kit.MAY_COME_FORWARD = True
        with mock.patch.object(kit, "run", Ran()), mock.patch.object(notify, "idle_seconds", return_value=12.0):
            with self.assertRaises(kit.MayNotComeForward) as refused:
                notify.raise_app(4242)
        self.assertIn(str(self.marker), str(refused.exception))
        self.assertIn("600 s without input", str(refused.exception))


if __name__ == "__main__":
    unittest.main()
