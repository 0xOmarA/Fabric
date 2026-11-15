"""The checks of the real-app rows that used to pass without having looked, each fed what made it pass: a read of the
window the driver could not make, a message that shows only in the sidebar's preview, a conversation that is not the
open one or has not loaded, a warning row outside the transcript, and a unified log read that returned nothing or
returned only what a `log show` without debug and private data gives. Each must now fail the row (raise `kit.Fail`,
which run.py reports as FAIL), and pass on the real thing.

Run: /usr/bin/python3 -B -m unittest test_check_strength (in scripts/acceptance)
"""

from __future__ import annotations

import itertools
import json
import subprocess
import sys
import tempfile
import types
import unittest
from datetime import datetime
from pathlib import Path
from typing import Any, Dict, List, Optional
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import backends  # noqa: E402
import kit  # noqa: E402
import rowcheck  # noqa: E402
import steps  # noqa: E402

ROOM = "Quiet 1a2b"
OTHER = "Lobby 3c4d"


def node(path: str, role: str, title: str = "", description: str = "", value: str = "") -> Dict[str, Any]:
    return {"path": path, "role": role, "subrole": "", "title": title, "description": description, "value": value}


def window(room: Optional[str], transcript: List[str], sidebar: List[str], loaded: bool = True,
           thread: Optional[List[str]] = None) -> List[Dict[str, Any]]:
    """A main window as the driver prints it: the room list (each conversation's cell with its last message as a
    preview), the conversation header naming `room`, and the transcript table "Messages" holding `transcript` (none
    while not `loaded`); with `thread`, a thread card with a Messages table of its own."""
    nodes = [node("0", "AXWindow", title="Fabric"), node("0/0", "AXOutline", description="Rooms")]
    for index, line in enumerate(sidebar):
        nodes.append(node(f"0/0/{index}", "AXCell", description=line))
    if room is not None:
        nodes.append(node("0/1", "AXGroup", description="Conversation header", value=room))
        nodes.append(node("0/1/0", "AXStaticText", description=room))
    if loaded:
        nodes.append(node("0/2", "AXTable", description="Messages"))
        for index, text in enumerate(transcript):
            nodes.append(node(f"0/2/{index}", "AXRow"))
            nodes.append(node(f"0/2/{index}/0", "AXCell", description=f"carol, 3:25 AM, {text}"))
    if thread is not None:
        nodes.append(node("0/3", "AXGroup", description="Thread, 2 replies"))
        nodes.append(node("0/3/0", "AXTable", description="Messages"))
        for index, text in enumerate(thread):
            nodes.append(node(f"0/3/0/{index}", "AXCell", description=f"bob, 3:26 AM, {text}"))
    return nodes


class FakeApp:
    """The read side of `kit.App` over a scripted window: each read takes the next window (the last one repeats); a
    window of None is a read the driver could not make."""

    def __init__(self, *windows: Optional[List[Dict[str, Any]]]):
        self.windows = list(windows)
        self.reads = 0

    def tree(self, depth: int = 60) -> List[Dict[str, Any]]:
        shown = self.windows[min(self.reads, len(self.windows) - 1)]
        self.reads += 1
        if shown is None:
            raise kit.ReadFailed(f"tree {depth}", 2, "no windows")
        return shown

    def texts(self) -> List[str]:
        return kit.tree_texts(self.tree())

    def find(self, **query: Any) -> Optional[Dict[str, Any]]:
        return kit.first_match(self.tree(), **query)


def fake_row() -> types.SimpleNamespace:
    notes: List[str] = []
    row = types.SimpleNamespace(notes=notes, note=notes.append,
                                wait=lambda *a, **k: kit.Row.wait(None, *a, **k))  # type: ignore[arg-type]
    return row


def quick_clock() -> mock._patch:
    return mock.patch.object(kit.time, "sleep", lambda s: None)


# MARK: A failed read


class FailedReads(unittest.TestCase):
    """An outside-driver `kit.App` whose driver answers each call with the status the check gives."""

    def setUp(self) -> None:
        self.answers: List[int] = []
        row = types.SimpleNamespace(driver=backends.OUTSIDE, id="R1", measures=False, driver_check=None, comparison=None,
                                    blind=False)
        self.row = row
        self.app = kit.App(row, 4242)
        for patch in (mock.patch.object(kit, "drive", self.driver), mock.patch.object(kit, "windows_unreachable", lambda: False),
                      mock.patch.object(kit, "alive", lambda pid: True), quick_clock()):
            patch.start()
            self.addCleanup(patch.stop)

    def driver(self, argv: list, overrides: object = None, timeout: float = 60, check: bool = False) -> subprocess.CompletedProcess:
        status = self.answers.pop(0) if len(self.answers) > 1 else self.answers[0]
        out = '{"path": "0/1", "role": "AXButton", "title": "Send"}\n' if status == 0 else ""
        return subprocess.CompletedProcess(argv, status, out, {2: "no windows", 5: "busy"}.get(status, ""))

    def test_texts_tree_and_find_raise_on_a_read_the_driver_could_not_make(self) -> None:
        for status in (2, 5, 1):
            self.answers = [status]
            with self.assertRaises(kit.ReadFailed, msg=f"texts, status {status}"):
                self.app.texts()
            with self.assertRaises(kit.ReadFailed, msg=f"tree, status {status}"):
                self.app.tree()
            with self.assertRaises(kit.ReadFailed, msg=f"find, status {status}"):
                self.app.find(role="AXButton", exact="Join")

    def test_find_answers_none_only_for_a_read_that_matched_nothing(self) -> None:
        self.answers = [3]
        self.assertIsNone(self.app.find(role="AXButton", exact="Join"))
        self.answers = [0]
        self.assertEqual(self.app.find(role="AXButton", exact="Send")["title"], "Send")

    def test_a_quick_look_at_an_ending_process_still_answers_none(self) -> None:
        self.answers = [2]
        self.assertIsNone(self.app.find(role="AXSheet", exact="Quit Fabric?", quick=True))

    def test_an_absence_check_over_a_failed_read_fails_the_row(self) -> None:
        # The shape of D2's "the held message's text is not shown" and A6's "not the other account's room".
        self.answers = [2]
        with self.assertRaises(kit.Fail):
            steps.shown_of(self.app, ["held key 4f2a"], ROOM)
        with self.assertRaises(kit.Fail):
            steps.find_absent(self.app, dict(role="AXRadioButton", label="Home"), label="Sign in to Matrix")

    def test_a_wait_reads_a_failed_read_again_and_fails_naming_it(self) -> None:
        self.answers = [2]
        with mock.patch.object(kit.time, "monotonic", side_effect=itertools.count(0.0, 0.5)):
            with self.assertRaises(kit.Fail) as failure:
                kit.Row.wait(None, "the hidden card to go", lambda: self.app.find(role="AXLink", label="Preview") is None, 1.5)  # type: ignore[arg-type]
        self.assertIn("could not be read", str(failure.exception))

    def test_a_wait_passes_once_the_read_succeeds(self) -> None:
        self.answers = [2, 2, 3]
        found = kit.Row.wait(None, "the hidden card to go", lambda: self.app.find(role="AXLink", label="Preview") is None, 30)  # type: ignore[arg-type]
        self.assertTrue(found)


class Anchors(unittest.TestCase):
    """An absence is read in a read that shows something known to be there."""

    def test_a_read_without_the_anchor_proves_nothing_absent(self) -> None:
        empty = FakeApp(window(None, [], []))
        with self.assertRaises(kit.Fail) as failure:
            steps.shown_of(empty, ["bob before the block"], ROOM)
        self.assertIn("proves nothing absent", str(failure.exception))

    def test_with_the_anchor_the_absent_text_is_named_or_not(self) -> None:
        app = FakeApp(window(ROOM, ["carol before"], [f"{ROOM}, carol before"]))
        self.assertEqual(steps.shown_of(app, ["bob before", "carol before"], ROOM), ["carol before"])

    def test_find_absent_needs_its_anchor_and_finds_what_is_there(self) -> None:
        bare = FakeApp([node("0", "AXWindow")])
        with self.assertRaises(kit.Fail):
            steps.find_absent(bare, dict(role="AXButton", exact="Google"), subrole="AXSecureTextField")
        drawn = FakeApp([node("0", "AXWindow"), node("0/1", "AXButton", title="Google"),
                         dict(node("0/2", "AXTextField"), subrole="AXSecureTextField")])
        with self.assertRaises(kit.Fail):
            steps.find_absent(drawn, dict(role="AXButton", exact="Google"), subrole="AXSecureTextField")
        clean = FakeApp([node("0", "AXWindow"), node("0/1", "AXButton", title="Google")])
        self.assertEqual(steps.find_absent(clean, dict(role="AXButton", exact="Google"), subrole="AXSecureTextField")["path"], "0/1")


# MARK: The sidebar's preview


class Transcript(unittest.TestCase):
    def test_a_message_only_in_the_sidebars_preview_is_not_in_the_transcript(self) -> None:
        # B2's shape: bob's message is the room's last, so the room list's cell quotes it.
        app = FakeApp(window(ROOM, ["earlier"], [f"{ROOM}, live message 0 9f8e"]))
        self.assertTrue(steps.shows_anywhere(app, "live message 0 9f8e"))
        self.assertFalse(steps.transcript_shows(app, ROOM, "live message 0 9f8e"))

    def test_a_wait_on_a_sidebar_only_message_fails_naming_what_the_transcript_showed(self) -> None:
        app = FakeApp(window(ROOM, ["earlier"], [f"{ROOM}, live message 0 9f8e"]))
        row = fake_row()
        with quick_clock(), mock.patch.object(kit.time, "monotonic", side_effect=itertools.count(0.0, 0.5)):
            with self.assertRaises(kit.Fail) as failure:
                steps.wait_transcript_shows(row, app, ROOM, "live message 0 9f8e", timeout=1)  # type: ignore[arg-type]
        self.assertIn("earlier", str(failure.exception))

    def test_the_message_in_another_conversations_transcript_does_not_count(self) -> None:
        app = FakeApp(window(OTHER, ["live message 0 9f8e"], [ROOM, OTHER]))
        self.assertFalse(steps.transcript_shows(app, ROOM, "live message 0 9f8e"))

    def test_a_thread_cards_table_is_not_the_transcript(self) -> None:
        app = FakeApp(window(ROOM, ["root"], [ROOM], thread=["first thread reply"]))
        self.assertFalse(steps.transcript_shows(app, ROOM, "first thread reply"))
        self.assertTrue(steps.transcript_shows(app, ROOM, "root"))

    def test_the_message_in_the_open_conversations_transcript_counts(self) -> None:
        app = FakeApp(window(ROOM, ["live message 0 9f8e"], [f"{ROOM}, live message 0 9f8e"]))
        self.assertTrue(steps.transcript_shows(app, ROOM, "live message 0 9f8e"))

    def test_the_header_names_the_room_by_its_heading_too(self) -> None:
        tree = window(ROOM, ["hello"], [ROOM])
        tree[next(i for i, n in enumerate(tree) if n["role"] == "AXGroup")]["value"] = ""
        self.assertTrue(steps.transcript_shows(FakeApp(tree), ROOM, "hello"))


class BlockedMessages(unittest.TestCase):
    """B12: bob's messages gone from a transcript proven loaded."""

    def run_lacks(self, app: FakeApp) -> types.SimpleNamespace:
        row = fake_row()
        with quick_clock(), mock.patch.object(steps.time, "sleep", lambda s: None), \
                mock.patch.object(steps.time, "monotonic", side_effect=[0.0, 1.0, 11.0]):
            steps.transcript_lacks_for(row, app, ROOM, ["bob while blocked"], "carol while bob is blocked", "bob's messages")  # type: ignore[arg-type]
        return row

    def test_a_transcript_still_loading_fails_instead_of_passing(self) -> None:
        app = FakeApp(window(ROOM, [], [ROOM], loaded=False))
        with self.assertRaises(kit.Fail) as failure:
            self.run_lacks(app)
        self.assertIn("no transcript is drawn", str(failure.exception))

    def test_a_failed_read_fails_instead_of_passing(self) -> None:
        with self.assertRaises(kit.ReadFailed):
            self.run_lacks(FakeApp(None))

    def test_the_sidebar_holding_carols_message_does_not_stand_in_for_the_transcript(self) -> None:
        app = FakeApp(window(ROOM, ["older"], [f"{ROOM}, carol while bob is blocked"]))
        with self.assertRaises(kit.Fail):
            self.run_lacks(app)

    def test_bobs_message_back_in_the_transcript_fails(self) -> None:
        app = FakeApp(window(ROOM, ["carol while bob is blocked"], [ROOM]),
                      window(ROOM, ["carol while bob is blocked", "bob while blocked"], [ROOM]))
        with self.assertRaises(kit.Fail) as failure:
            self.run_lacks(app)
        self.assertIn("bob while blocked", str(failure.exception))

    def test_a_loaded_transcript_without_bob_passes_on_every_read(self) -> None:
        app = FakeApp(window(ROOM, ["carol before", "carol while bob is blocked"], [ROOM]))
        row = self.run_lacks(app)
        self.assertEqual(app.reads, 2)
        self.assertIn("each showing", row.notes[-1])

    def test_the_wait_for_bobs_message_to_leave_keeps_reading_until_carols_shows(self) -> None:
        app = FakeApp(window(ROOM, [], [ROOM], loaded=False), window(ROOM, ["bob before", "carol before"], [ROOM]),
                      window(ROOM, ["carol before"], [ROOM]))
        row = fake_row()
        with quick_clock():
            steps.wait_transcript_lacks(row, app, ROOM, ["bob before"], "carol before", "bob's message to leave")  # type: ignore[arg-type]
        self.assertEqual(app.reads, 3)


# MARK: Rows that measured another element


class RowsElements(unittest.TestCase):
    def test_d6_takes_no_warning_from_the_room_list(self) -> None:
        import rows_d6
        app = FakeApp(window(ROOM, ["from bob's signed laptop"], [f"{ROOM}, bob sent a message from an unverified device"]))
        self.assertEqual(rows_d6.warned_cells(app), [])
        self.assertEqual(rows_d6.message_rows(app, "unverified"), [])
        marked = FakeApp(window(ROOM, ["Hidden: sent from a device bob hasn't verified."], [ROOM]))
        self.assertTrue(rows_d6.warned_cells(marked))

    def test_b22_measures_only_inside_the_transcript(self) -> None:
        import rows_b18_b22
        asked: List[str] = []

        class Measured(FakeApp):
            def ax(self, command: str, query: str, check: bool = True) -> subprocess.CompletedProcess:
                asked.append(query)
                return subprocess.CompletedProcess([command], 0, "", "")

        rows_b18_b22.message_row(Measured(window(ROOM, ["sum"], [f"{ROOM}, sum"])), "sum")
        self.assertEqual(asked, ["label=sum;within=0/2"])
        asked.clear()
        self.assertIsNone(rows_b18_b22.message_row(Measured(window(ROOM, [], [f"{ROOM}, sum"], loaded=False)), "sum"))
        self.assertEqual(asked, [])

    def test_i4_counts_no_cell_while_no_transcript_is_drawn(self) -> None:
        import rows_i4_i5
        app = FakeApp(window(ROOM, [], [f"{ROOM}, echo 7"], loaded=False))
        self.assertEqual(rows_i4_i5.echo_rows(app, "echo 7"), [])
        drawn = FakeApp(window(ROOM, ["echo 7"], [f"{ROOM}, echo 7"]))
        self.assertEqual(len(rows_i4_i5.echo_rows(drawn, "echo 7")), 1)


class OldNames(unittest.TestCase):
    def test_rowcheck_refuses_the_whole_window_search_under_its_old_names(self) -> None:
        found = rowcheck.violations("import steps\nsteps.wait_shows(t, app, text)\nsteps.shows(app, text)\n", "rows_x.py")
        self.assertEqual(len(found), 2)
        self.assertIn("transcript_shows", found[0])
        self.assertEqual(rowcheck.violations("import steps\nsteps.wait_shows_anywhere(t, app, name)\n", "rows_x.py"), [])


# MARK: The unified log


class MarkedApp:
    """An app of the row that writes its marker through the in-app driver (`axdrive --in-app ... log-marker`)."""

    def __init__(self, pid: int, refuses: bool = False):
        self.pid = pid
        self.socket = Path("/private/tmp/fabric-acceptance/7/D1/root/driver/socket")
        self.markers: List[str] = []
        self.refuses = refuses

    def alive(self) -> bool:
        return True

    def ax(self, command: str, text: str, check: bool = True, backend: str = "") -> subprocess.CompletedProcess:
        assert command == "log-marker" and backend == backends.IN_APP
        if self.refuses:
            return subprocess.CompletedProcess([command], 64, "", "unknown command log-marker")
        self.markers.append(text)
        return subprocess.CompletedProcess([command], 0, "logged\n", "")


class LeakScans(unittest.TestCase):
    """`kit.LeakScan` with the plist tool, the signing script and `log show` stood in for."""

    def setUp(self) -> None:
        self.folder = Path(tempfile.mkdtemp(prefix="leak-scan-", dir="/private/tmp"))
        self.addCleanup(lambda: __import__("shutil").rmtree(self.folder, True))
        self.row = types.SimpleNamespace(apps=[], bundle=self.folder / "Fabric.app", wall_start=datetime.now(),
                                         notes=[], wait=lambda *a, **k: kit.Row.wait(None, *a, **k))
        self.row.note = self.row.notes.append
        self.commands: List[List[str]] = []
        self.log: List[Dict[str, Any]] = []
        for patch in (mock.patch.object(kit, "run", self.run), mock.patch.object(kit, "LOG_MARKER_WAIT", 0), quick_clock()):
            patch.start()
            self.addCleanup(patch.stop)

    def run(self, command: List[str], check: bool = True, timeout: float = 120, **_: Any) -> subprocess.CompletedProcess:
        self.commands.append(command)
        out = "\n".join(json.dumps(e) for e in self.log) if command[0] == "/usr/bin/log" else ""
        return subprocess.CompletedProcess(command, 0, out, "")

    def scan(self, *apps: MarkedApp) -> kit.LeakScan:
        scan = kit.LeakScan(self.row)  # type: ignore[arg-type]
        self.row.apps.extend(apps)
        return scan

    def entry(self, pid: int, message: str, level: str = "Debug") -> Dict[str, Any]:
        return {"processID": pid, "eventMessage": message, "messageType": level, "subsystem": kit.SUBSYSTEM,
                "category": "platform"}

    def test_the_copy_keeps_debug_and_private_values_before_its_first_launch(self) -> None:
        self.scan()
        plist = next(c for c in self.commands if c[0] == "/usr/bin/plutil")
        self.assertEqual(json.loads(plist[4]), kit.PRIVATE_LOGGING)
        self.assertTrue(any(c[-2:] == ["sign", str(self.row.bundle)] for c in self.commands))
        self.row.apps.append(MarkedApp(1))
        with self.assertRaises(kit.SetupError):
            kit.LeakScan(self.row)  # type: ignore[arg-type]

    def test_an_empty_log_read_fails(self) -> None:
        scan = self.scan(MarkedApp(101))
        with self.assertRaises(kit.Fail) as failure:
            scan.leaks(["hunter2"])
        self.assertIn("did not return the marker", str(failure.exception))

    def test_a_read_without_the_apps_own_marker_fails_though_it_holds_other_lines(self) -> None:
        # What a `log show` without the debug level returned: the app's notices, no marker.
        scan = self.scan(MarkedApp(101))
        self.log = [self.entry(101, "sync answered 200", "Default")]
        with self.assertRaises(kit.Fail):
            scan.leaks(["hunter2"])

    def test_a_marker_read_as_private_fails(self) -> None:
        app = MarkedApp(101)
        scan = self.scan(app)
        scan.mark()
        self.log = [self.entry(101, f"{kit.LOG_MARKER}<private>")]
        with self.assertRaises(kit.Fail) as failure:
            scan.leaks(["hunter2"])
        self.assertIn("<private>", str(failure.exception))

    def test_a_logger_line_from_another_process_is_no_marker(self) -> None:
        app = MarkedApp(101)
        scan = self.scan(app)
        scan.mark()
        self.log = [self.entry(55, f"{kit.LOG_MARKER}{app.markers[0]}", "Default")]
        with self.assertRaises(kit.Fail):
            scan.leaks(["hunter2"])

    def test_no_app_to_write_the_marker_fails(self) -> None:
        scan = self.scan()
        with self.assertRaises(kit.Fail) as failure:
            scan.leaks(["hunter2"])
        self.assertIn("no app of the row wrote the marker", str(failure.exception))

    def test_an_app_that_cannot_write_the_marker_fails(self) -> None:
        scan = self.scan(MarkedApp(101, refuses=True))
        with self.assertRaises(kit.Fail):
            scan.leaks(["hunter2"])

    def test_with_the_marker_back_a_secret_is_found_and_never_quoted(self) -> None:
        app = MarkedApp(101)
        scan = self.scan(app)
        scan.mark()
        self.log = [self.entry(101, f"{kit.LOG_MARKER}{app.markers[0]}"),
                    self.entry(101, "token refreshed: hunter2", "Info"), self.entry(102, "agent idle", "Default")]
        found = scan.leaks(["hunter2", "absent"], pids=[102])
        self.assertEqual(len(found), 1)
        self.assertNotIn("hunter2", found[0])
        self.assertIn("7 characters", found[0])

    def test_with_the_marker_back_a_clean_log_passes_and_says_what_it_read(self) -> None:
        app = MarkedApp(101)
        scan = self.scan(app)
        scan.mark()
        self.log = [self.entry(101, f"{kit.LOG_MARKER}{app.markers[0]}"), self.entry(101, "sync answered 200", "Default")]
        self.assertEqual(scan.leaks(["hunter2"]), [])
        self.assertTrue(any("came back in clear" in note for note in self.row.notes))
        self.assertEqual([e["eventMessage"] for e in scan.checked_entries()], ["sync answered 200"])

    def test_a_marker_written_while_the_app_ran_counts_after_it_quit(self) -> None:
        app = MarkedApp(101)
        scan = self.scan(app)
        scan.mark()
        app.alive = lambda: False  # type: ignore[method-assign]
        self.log = [self.entry(101, f"{kit.LOG_MARKER}{app.markers[0]}")]
        self.assertEqual(scan.leaks(["hunter2"]), [])
        self.assertEqual(len(app.markers), 1)

    def test_the_words_never_go_into_the_log_predicate(self) -> None:
        app = MarkedApp(101)
        scan = self.scan(app)
        scan.mark()
        self.log = [self.entry(101, f"{kit.LOG_MARKER}{app.markers[0]}")]
        scan.leaks(["hunter2"])
        shows = [c for c in self.commands if c[0] == "/usr/bin/log"]
        self.assertTrue(shows)
        self.assertTrue(all("hunter2" not in " ".join(c) and "--debug" in c and "--info" in c for c in shows))


if __name__ == "__main__":
    unittest.main()
