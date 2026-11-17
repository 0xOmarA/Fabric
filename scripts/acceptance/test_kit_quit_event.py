"""The runner's quit event (`Row.quit_event`, row A13): it reaches the copy by one of two paths that cannot ask the person
at the Mac anything, and by nothing else. The outside driver's `quit-event` sends only when macOS says no consent is
needed (it prints `sent`); when it answers `would ask` (exit 5, nothing sent) the copy's own in-app driver delivers the
event to its own process. Any other answer fails the step without a second try, and a copy the row did not launch (no
socket) is refused, so no path that could prompt is ever taken.

The driver and the copy are stand-ins: `kit.run` answers as `axdrive quit-event` does, and the app records what its
in-app socket was asked.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_quit_event.py
"""

from __future__ import annotations

import subprocess
import sys
import types
import unittest
from pathlib import Path
from typing import Any, List, Optional, Tuple
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import backends  # noqa: E402
import kit  # noqa: E402


class SocketApp:
    """A launched copy: its pid, its in-app socket (None for a process the row did not launch) and the in-app requests."""

    def __init__(self, pid: int, socket: Optional[Path], answer: str = "sending quit", status: int = 0):
        self.pid = pid
        self.socket = socket
        self.requests: List[Tuple[Tuple[str, ...], Optional[str]]] = []
        self.answer = answer
        self.status = status

    def ax(self, *arguments: str, check: bool = True, backend: Optional[str] = None, quick: bool = False) -> Any:
        self.requests.append((arguments, backend))
        return subprocess.CompletedProcess(["axdrive", *arguments], self.status, self.answer + "\n", "")


class QuitEventPaths(unittest.TestCase):
    def deliver(self, driver: Tuple[int, str], app: SocketApp, logout: bool = False) -> Tuple[Any, List[List[str]]]:
        """`quit_event` for `app.pid` with the outside driver answering `driver` (exit status, output); returns what it
        returned (or raised) and every command the runner ran."""
        ran: List[List[str]] = []

        def run(argv: List[str], check: bool = True, **_: Any) -> subprocess.CompletedProcess:
            ran.append([str(a) for a in argv])
            return subprocess.CompletedProcess(argv, driver[0], driver[1] + "\n", "")

        row = types.SimpleNamespace(apps=[app], QUIT_OUTSIDE=kit.Row.QUIT_OUTSIDE, QUIT_SELF=kit.Row.QUIT_SELF)
        with mock.patch.object(kit, "run", run), mock.patch.object(kit, "valid_pid", lambda pid: True):
            try:
                outcome: Any = kit.Row.quit_event(row, app.pid, logout=logout)  # type: ignore[arg-type]
            except Exception as error:  # noqa: BLE001 - the outcome under test
                outcome = error
        return outcome, ran

    def test_a_driver_that_needs_no_consent_sends_it_and_nothing_else_is_asked(self) -> None:
        app = SocketApp(4242, Path("/tmp/socket"))
        outcome, ran = self.deliver((0, "sent"), app)
        self.assertEqual(outcome, kit.Row.QUIT_OUTSIDE)
        self.assertEqual([argv[1:] for argv in ran], [["quit-event", "4242"]])
        self.assertEqual(app.requests, [])

    def test_a_driver_that_would_ask_sends_nothing_and_the_copy_delivers_it_to_itself(self) -> None:
        app = SocketApp(4242, Path("/tmp/socket"), answer="sending logout")
        outcome, ran = self.deliver((5, "would ask -1744"), app, logout=True)
        self.assertEqual(outcome, kit.Row.QUIT_SELF)
        self.assertEqual([argv[1:] for argv in ran], [["quit-event", "4242", "logout"]])
        self.assertEqual(app.requests, [(("quit-event", "logout"), backends.IN_APP)])

    def test_a_copy_without_a_socket_is_refused_after_the_driver_would_ask(self) -> None:
        app = SocketApp(4242, None)
        outcome, ran = self.deliver((5, "would ask -1744"), app)
        self.assertIsInstance(outcome, kit.SetupError)
        self.assertIn("nothing was sent or prompted", str(outcome))
        self.assertEqual(len(ran), 1)

    def test_any_other_driver_answer_fails_without_another_path(self) -> None:
        app = SocketApp(4242, Path("/tmp/socket"))
        outcome, ran = self.deliver((4, "the quit event was not sent"), app)
        self.assertIsInstance(outcome, kit.Fail)
        self.assertEqual(len(ran), 1)
        self.assertEqual(app.requests, [])

    def test_a_copy_that_does_not_take_the_event_fails_the_step(self) -> None:
        app = SocketApp(4242, Path("/tmp/socket"), answer="unknown command quit-event", status=64)
        outcome, _ = self.deliver((5, "would ask -1744"), app)
        self.assertIsInstance(outcome, kit.Fail)

    def test_a_consent_check_that_never_answers_takes_the_in_app_path(self) -> None:
        app = SocketApp(4242, Path("/tmp/socket"))
        outcome, ran = self.deliver((5, "would ask (no answer in 5 s)"), app)
        self.assertEqual(outcome, kit.Row.QUIT_SELF)
        self.assertEqual(len(ran), 1)
        self.assertEqual(app.requests, [(("quit-event",), backends.IN_APP)])

    def test_a_driver_that_hangs_is_reported_with_the_pid_not_a_traceback(self) -> None:
        app = SocketApp(4242, Path("/tmp/socket"))
        timeouts: List[float] = []

        def run(argv: List[str], check: bool = True, timeout: float = 120, **_: Any) -> subprocess.CompletedProcess:
            timeouts.append(timeout)
            raise subprocess.TimeoutExpired(argv, timeout)

        row = types.SimpleNamespace(apps=[app], QUIT_OUTSIDE=kit.Row.QUIT_OUTSIDE, QUIT_SELF=kit.Row.QUIT_SELF)
        with mock.patch.object(kit, "run", run), mock.patch.object(kit, "valid_pid", lambda pid: True):
            with self.assertRaises(kit.Fail) as caught:
                kit.Row.quit_event(row, app.pid)  # type: ignore[arg-type]
        self.assertEqual(timeouts, [kit.QUIT_EVENT_TIMEOUT])
        self.assertLessEqual(kit.QUIT_EVENT_TIMEOUT, 15)
        self.assertIn("4242", str(caught.exception))
        self.assertEqual(app.requests, [])


class QuitEventDriverSource(unittest.TestCase):
    """The outside driver's `quit-event` (axdrive.swift), read as source: its consent check is addressed to the pid the
    event goes to, never to a bundle identifier the Apple event service may resolve to another process (row A13,
    2026-11-17: a stale record of an ended copy, and a check that never answered); it is bounded; and the send keeps
    `kAEDoNotPromptForUserConsent`."""

    def quit_case(self) -> str:
        source = (Path(__file__).resolve().parent / "axdrive.swift").read_text()
        start = source.index('case "quit-event":')
        return source[start:source.index("\ndefault:", start)]

    def test_the_consent_check_is_addressed_to_the_pid(self) -> None:
        case = self.quit_case()
        self.assertIn("NSAppleEventDescriptor(processIdentifier: pid)", case)
        self.assertIn("AEDeterminePermissionToAutomateTarget(target.aeDesc", case)
        self.assertNotIn("bundleIdentifier", case)

    def test_the_check_is_bounded_and_the_send_never_asks(self) -> None:
        case = self.quit_case()
        self.assertIn("answered.wait(timeout: .now() + 5)", case)
        self.assertIn('print("would ask (no answer in 5 s)")', case)
        self.assertIn("rawValue: 0x0002_0000", case)
        self.assertIn("AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(kCoreEventClass), "
                      "AEEventID(kAEQuitApplication), false)", case)


if __name__ == "__main__":
    unittest.main()
