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

    def test_a_partial_tree_is_read_again_and_only_a_whole_one_is_handed_back(self) -> None:
        # Status 7: some of the app's answers timed out, so elements' children are missing (B29, 2026-11-18).
        calls: List[int] = []
        answers = [kit.PARTIAL_TREE, 0]

        def driver(argv: list, overrides: object = None, timeout: float = 60, check: bool = False) -> subprocess.CompletedProcess:
            calls.append(1)
            status = answers.pop(0)
            out = '{"path": "w0/1", "role": "AXButton", "title": "Send"}\n'
            return subprocess.CompletedProcess(argv, status, out, "the app did not answer 3 read(s)" if status else "")

        with mock.patch.object(kit, "drive", driver):
            self.assertEqual([n["title"] for n in self.app.tree()], ["Send"])
        self.assertEqual(len(calls), 2)

    def test_a_tree_partial_on_every_read_fails_naming_it(self) -> None:
        calls: List[int] = []

        def driver(argv: list, overrides: object = None, timeout: float = 60, check: bool = False) -> subprocess.CompletedProcess:
            calls.append(1)
            return subprocess.CompletedProcess(argv, kit.PARTIAL_TREE, '{"path": "w0", "role": "AXWindow"}\n',
                                               "the app did not answer 2 read(s) within the 5.0 s messaging timeout")

        with mock.patch.object(kit, "drive", driver), self.assertRaises(kit.ReadFailed) as caught:
            self.app.tree()
        self.assertEqual(caught.exception.status, kit.PARTIAL_TREE)
        self.assertIn("messaging timeout", str(caught.exception))
        self.assertEqual(len(calls), kit.PARTIAL_TREE_READS)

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

    def test_a_thread_card_drawn_before_the_transcript_is_still_not_it(self) -> None:
        tree = window(ROOM, ["root"], [ROOM], thread=["first thread reply"])
        card = [n for n in tree if n["path"].startswith("0/3")]
        rest = [n for n in tree if not n["path"].startswith("0/3")]
        app = FakeApp(rest[:2] + card + rest[2:])
        self.assertFalse(steps.transcript_shows(app, ROOM, "first thread reply"))
        self.assertTrue(steps.transcript_shows(app, ROOM, "root"))

    def test_the_message_in_the_open_conversations_transcript_counts(self) -> None:
        app = FakeApp(window(ROOM, ["live message 0 9f8e"], [f"{ROOM}, live message 0 9f8e"]))
        self.assertTrue(steps.transcript_shows(app, ROOM, "live message 0 9f8e"))

    # Row B10 on develop e6cc887e9, 2026-11-16: the direct chat with carol, its header and its transcript as the row's
    # failure printed them. The message was drawn; the row asked for "carol", and the chat is "carol 💕".
    B10_TRANSCRIPT = ["Today", "alice 💕, 1:11\u202fPM, first to carol a7d1d4",
                      "carol 💕, 1:11\u202fPM, \u2068carol 💕\u2069 joined",
                      "alice 💕, 1:11\u202fPM, from the Mac in carol 7b3400", "New messages",
                      "carol 💕, 1:11\u202fPM, from carol in carol fe707b"]

    def b10_window(self, header: str) -> List[Dict[str, Any]]:
        tree = window(header, [], ["carol 💕, from carol in carol fe707b"])
        table = next(n["path"] for n in tree if n["role"] == "AXTable")
        tree += [node(f"{table}/{i}/0", "AXCell", description=text) for i, text in enumerate(self.B10_TRANSCRIPT)]
        return tree

    def test_b10s_direct_chat_is_named_by_the_persons_whole_display_name(self) -> None:
        app = FakeApp(self.b10_window("carol 💕"))
        self.assertFalse(steps.transcript_shows(app, "carol", "from carol in carol fe707b"))
        self.assertTrue(steps.transcript_shows(app, "carol 💕", "from carol in carol fe707b"))

    def test_a_name_isolated_in_direction_marks_is_the_same_name(self) -> None:
        app = FakeApp(self.b10_window("\u2068carol 💕\u2069"))
        self.assertTrue(steps.transcript_shows(app, "carol 💕", "from carol in carol fe707b"))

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
    def test_d6_reads_the_full_message_then_its_shield_in_the_transcript(self) -> None:
        import rows_d6
        body = "the test message has a second sentence."
        marked = f"{body}, unverified device"
        room_id, event = "!trust:example.org", "$unsigned-message"
        tree_with_label = window(ROOM, [marked], [ROOM])
        drawn = dict(room=room_id, event=event, shown=True, text=True, label=marked,
                     marks=[{"shape": "symbol(FabricUI.SymbolName.exclamationmarkShield, size: 11.0)"}])
        row = fake_row()
        checks = rows_d6.Expectations(row)
        with mock.patch.object(rows_d6, "drawn_rows", return_value=[drawn]):
            rows_d6.check_unsigned_message(row, FakeApp(tree_with_label), ROOM, room_id, event, body, checks)
        checks.settle()
        self.assertIn(marked, row.notes[-1])

        for reason, tree in (
            ("shield only in the room preview", window(ROOM, [body], [f"{ROOM}, {marked}"])),
            ("message cut short", window(ROOM, ["the test message, unverified device"], [ROOM])),
            ("shield before the body", window(ROOM, [f"unverified device, {body}"], [ROOM])),
            ("shield on another row", window(ROOM, [body, "unverified device"], [ROOM])),
            ("shield in another conversation", window(OTHER, [marked], [ROOM, OTHER])),
            ("old explanation", window(ROOM, [f"{body}, sent from a device the sender hasn't verified"], [ROOM])),
            ("hidden disclosure still present", window(ROOM, [marked, "Hidden: Show Message"], [ROOM])),
        ):
            with self.subTest(reason=reason), quick_clock(), mock.patch.object(rows_d6, "drawn_rows", return_value=[drawn]), \
                    mock.patch.object(kit.time, "monotonic", side_effect=itertools.count(0.0, 31.0)):
                row = fake_row()
                checks = rows_d6.Expectations(row)
                with self.assertRaises(kit.Fail):
                    rows_d6.check_unsigned_message(row, FakeApp(tree), ROOM, room_id, event, body, checks)
                    checks.settle()

        for reason, row_state in (
            ("glyph missing", dict(drawn, marks=[])),
            ("thread copy", dict(drawn, thread="$thread")),
            ("another event", dict(drawn, event="$different-message")),
            ("another room", dict(drawn, room="!other:example.org")),
            ("outside the visible transcript", dict(drawn, shown=False)),
        ):
            with self.subTest(reason=reason), quick_clock(), \
                    mock.patch.object(rows_d6, "drawn_rows", return_value=[row_state]), \
                    mock.patch.object(kit.time, "monotonic", side_effect=itertools.count(0.0, 31.0)):
                row = fake_row()
                with self.assertRaisesRegex(kit.Fail, "shield glyph drawn"):
                    rows_d6.check_unsigned_message(row, FakeApp(tree_with_label), ROOM, room_id, event, body,
                                                   rows_d6.Expectations(row))

    def test_d6_reads_refusals_from_the_transcript_only(self) -> None:
        import rows_d6
        app = FakeApp(window(ROOM, ["the test message"], [f"{ROOM}, Sender could not be confirmed"]))
        self.assertEqual(rows_d6.refused_rows(app, rows_d6.SENDER_MISMATCH), [])
        refused = FakeApp(window(ROOM, ["probe, Sender could not be confirmed"], [ROOM]))
        self.assertEqual(rows_d6.refused_rows(refused, rows_d6.SENDER_MISMATCH), ["carol, 3:25 AM, probe, Sender could not be confirmed"])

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
        for patch in (mock.patch.object(kit, "run", self.fake_run), mock.patch.object(kit, "LOG_MARKER_WAIT", 0), quick_clock()):
            patch.start()
            self.addCleanup(patch.stop)

    def fake_run(self, command: List[str], check: bool = True, timeout: float = 120, **_: Any) -> subprocess.CompletedProcess:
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


# MARK: The second audit's rows


class DeadThread:
    def is_alive(self) -> bool:
        return False


class LiveThread:
    def is_alive(self) -> bool:
        return True


class ConnectionWatcher(unittest.TestCase):
    """A12's lsof watcher (`rows_first_contact.Connections`) without its thread."""

    def watcher(self, alive: bool = True) -> Any:
        import rows_first_contact
        watch = rows_first_contact.Connections.__new__(rows_first_contact.Connections)
        watch.allowed = {"127.0.0.1:9009"}
        watch.found, watch.stage_polls, watch.stage_proven, watch.errors = {}, {}, {}, []
        watch.polls = 0
        watch._stage = "sign-in"
        watch.stage_started = 100.0
        watch.thread = LiveThread() if alive else DeadThread()
        return watch

    PROXY = "p42\ncFabric\nnTCP 127.0.0.1:50000->127.0.0.1:9009\n"

    def problems(self, watch: Any, now: float) -> List[str]:
        with mock.patch.object(kit.time, "monotonic", lambda: now):
            return watch.problems("sign-in")

    def test_a_dead_watcher_fails_the_stage(self) -> None:
        watch = self.watcher(alive=False)
        watch.read(self.PROXY, [42])
        self.assertTrue(any("thread has ended" in p for p in self.problems(watch, 101.0)))

    def test_a_failed_poll_fails_the_stage(self) -> None:
        watch = self.watcher()
        watch.read(self.PROXY, [42])
        watch.errors.append("sign-in: TimeoutExpired: lsof")
        self.assertTrue(any("polls failed" in p for p in self.problems(watch, 101.0)))

    def test_too_few_polls_for_the_stages_length_fail(self) -> None:
        watch = self.watcher()
        watch.read(self.PROXY, [42])
        self.assertTrue(any("fewer than" in p for p in self.problems(watch, 160.0)))

    def test_no_poll_that_saw_the_proxy_proves_nothing(self) -> None:
        watch = self.watcher()
        watch.read("p42\ncFabric\n", [42])
        self.assertTrue(any("saw the app's connection to the proxy" in p for p in self.problems(watch, 101.0)))

    def test_a_poll_naming_other_processes_does_not_count(self) -> None:
        watch = self.watcher()
        watch.read("p7\ncother\nnTCP 127.0.0.1:1->127.0.0.1:9009\n", [42])
        self.assertEqual(watch.stage_polls, {})

    def test_enough_polls_that_saw_the_proxy_vouch_and_a_third_party_is_found(self) -> None:
        watch = self.watcher()
        for _ in range(12):
            watch.read(self.PROXY + "nTCP 127.0.0.1:50001->17.253.144.10:443\n", [42])
        self.assertEqual(self.problems(watch, 160.0), [])
        self.assertIn("17.253.144.10:443", watch.found)


class OwnerSampler(unittest.TestCase):
    """L3's sampler (`rows_l.StoreSampler`) without its thread."""

    def sampler(self, real: List[float], marks: List[float], errors: List[str] = ()) -> Any:
        import threading
        import rows_l
        sampler = rows_l.StoreSampler.__new__(rows_l.StoreSampler)
        sampler.lock = threading.Lock()
        sampler.real, sampler.marks, sampler.errors = list(real), list(marks), list(errors)
        sampler.running = True
        sampler.thread = LiveThread()
        return sampler

    def test_the_rows_own_samples_alone_do_not_vouch(self) -> None:
        self.assertTrue(self.sampler([1.0, 2.0], [0.0, 10.0]).gaps())

    def test_a_failed_reading_fails(self) -> None:
        self.assertTrue(self.sampler([float(i) for i in range(1, 10)], [0.0, 10.0], ["TimeoutExpired: lsof"]).gaps())

    def test_a_dead_sampler_fails(self) -> None:
        sampler = self.sampler([float(i) for i in range(1, 10)], [0.0, 10.0])
        sampler.thread = DeadThread()
        self.assertTrue(sampler.gaps())

    def test_the_row_waits_for_five_readings_of_its_own_before_it_marks_a_hand_over(self) -> None:
        sampler = self.sampler([0.5, 0.7, 1.1, 1.4, 1.6], [0.0])
        sampler.settle(fake_row(), "without a client")

    def test_a_sampler_that_stopped_reading_fails_the_wait_for_its_readings(self) -> None:
        sampler = self.sampler([0.5, 0.7], [0.0])
        sampler.SETTLE_BOUND = 1
        with quick_clock(), mock.patch.object(kit.time, "monotonic", side_effect=itertools.count(0.0, 0.5)):
            with self.assertRaises(kit.Fail) as failure:
                sampler.settle(fake_row(), "without a client")
        self.assertIn("fewer than 5 readings", str(failure.exception))

    def test_five_readings_between_each_pair_of_waits_vouch(self) -> None:
        self.assertEqual(self.sampler([float(i) for i in range(1, 20)], [0.0, 6.5, 13.0]).gaps(), [])


class TurnPassword(unittest.TestCase):
    """G4's MESSAGE-INTEGRITY check, over an Allocate built as RFC 5389 builds one (FINGERPRINT after it)."""

    def allocate(self, username: str, password: str) -> bytes:
        import hashlib
        import hmac
        import struct
        import zlib
        import rows_g
        encode = rows_g.TurnStub._encode
        body = encode(0x0006, username.encode()) + encode(0x0014, b"fabric") + encode(0x0015, b"nonce1234")
        transaction = b"\x01" * 12
        header = struct.pack("!HHI", 0x0003, len(body) + 24, 0x2112A442) + transaction
        key = hashlib.md5(f"{username}:fabric:{password}".encode()).digest()
        mac = hmac.new(key, header + body, hashlib.sha1).digest()
        signed = body + struct.pack("!HH", 0x0008, 20) + mac
        header = struct.pack("!HHI", 0x0003, len(signed) + 8, 0x2112A442) + transaction
        crc = (zlib.crc32(header + signed) ^ 0x5354554E) & 0xFFFFFFFF
        return header + signed + struct.pack("!HHI", 0x8028, 4, crc)

    def test_the_issued_password_holds_and_any_other_does_not(self) -> None:
        import rows_g
        message = self.allocate("1763337600:alice", "issued-password")
        self.assertTrue(rows_g.TurnStub.integrity_holds(message, "1763337600:alice", "issued-password"))
        self.assertFalse(rows_g.TurnStub.integrity_holds(message, "1763337600:alice", ""))
        self.assertFalse(rows_g.TurnStub.integrity_holds(message, "1763337600:alice", "stale-password"))

    def test_a_later_username_is_checked_with_its_own_issued_password(self) -> None:
        # G4 failed on develop e6cc887e9: the row fetched /voip/turnServer before Fabric did, so Fabric's username had a
        # later expiry, and the row checked Fabric's Allocate with the password issued for the row's own username.
        import rows_g
        secret = "acceptance-turn"
        rows, fabrics = "1794911755:@alice:localhost", "1794911761:@alice:localhost"
        message = self.allocate(fabrics, rows_g.TurnStub.issued_password(secret, fabrics))
        self.assertFalse(rows_g.TurnStub.integrity_holds(message, fabrics, rows_g.TurnStub.issued_password(secret, rows)))
        self.assertTrue(rows_g.TurnStub.integrity_holds(message, fabrics, rows_g.TurnStub.issued_password(secret, fabrics)))
        self.assertFalse(rows_g.TurnStub.integrity_holds(message, fabrics, rows_g.TurnStub.issued_password("other", fabrics)))

    def test_a_request_without_message_integrity_fails(self) -> None:
        import struct
        import rows_g
        body = rows_g.TurnStub._encode(0x0006, b"1763337600:alice")
        message = struct.pack("!HHI", 0x0003, len(body), 0x2112A442) + b"\x01" * 12 + body
        self.assertFalse(rows_g.TurnStub.integrity_holds(message, "1763337600:alice", "issued-password"))


class ServerAbsence(unittest.TestCase):
    """`matrix.User.text_absent` over a stood-in history."""

    def absent(self, events: List[Dict[str, Any]], text: str = "from alice 1f2e") -> Any:
        import matrix
        user = matrix.User("http://127.0.0.1:1", "@bob:localhost", "pw", "token", "DEV")
        with mock.patch.object(matrix.User, "history", lambda self, room, **_: events):
            return user.text_absent("!room:localhost", text)

    CREATE = {"type": "m.room.create", "event_id": "$c"}

    def test_a_read_that_did_not_reach_the_beginning_proves_nothing(self) -> None:
        self.assertFalse(self.absent([{"type": "m.room.message", "event_id": "$1", "content": {"body": "hi"}}])[0])

    def test_an_encrypted_room_proves_nothing(self) -> None:
        self.assertFalse(self.absent([self.CREATE, {"type": "m.room.encrypted", "event_id": "$1", "content": {}}])[0])

    def test_the_text_found_or_absent_over_a_whole_readable_history(self) -> None:
        here = {"type": "m.room.message", "event_id": "$1", "content": {"body": "from alice 1f2e"}}
        self.assertFalse(self.absent([self.CREATE, here])[0])
        self.assertTrue(self.absent([self.CREATE, dict(here, content={"body": "other"})])[0])


class DeliveredNotifications(unittest.TestCase):
    def test_a_self_test_that_listed_nothing_is_no_read(self) -> None:
        row = types.SimpleNamespace(self_test=lambda name: [{"event": "started"}])
        with self.assertRaises(kit.Fail):
            kit.Row.delivered(row)  # type: ignore[arg-type]
        listed = types.SimpleNamespace(self_test=lambda name: [{"event": "delivered", "notifications": []}])
        self.assertEqual(kit.Row.delivered(listed), [])  # type: ignore[arg-type]


class OpenMenuReads(unittest.TestCase):
    """A16's read of a menu that just opened (`rows_a16.open_menu_items`): an empty read of a menu on screen is read
    again, never taken for the menu's content."""

    def read(self, answers: List[List[Dict[str, Any]]], on_screen: List[bool]) -> Any:
        import rows_a16
        row = fake_row()
        answers, on_screen = list(answers), list(on_screen)
        items = lambda app: answers.pop(0) if len(answers) > 1 else answers[0]  # noqa: E731
        shown = lambda app: [{"layer": 101}] if (on_screen.pop(0) if len(on_screen) > 1 else on_screen[0]) else []  # noqa: E731
        with mock.patch.object(rows_a16, "menu_items", items), mock.patch.object(rows_a16, "open_menus", shown), \
                quick_clock(), mock.patch.object(kit.time, "monotonic", side_effect=itertools.count(0.0, 0.5)):
            return rows_a16.open_menu_items(row, None, "the message “hi”"), row  # type: ignore[arg-type]

    ADD = {"title": "Add reaction…", "path": "m/1"}

    def test_an_empty_read_of_an_open_menu_is_read_again(self) -> None:
        items, row = self.read([[], [self.ADD]], [True])
        self.assertEqual(items, [self.ADD])
        self.assertIn("on read 2", row.notes[-1])

    def test_a_menu_that_closed_unread_fails_saying_so(self) -> None:
        with self.assertRaises(kit.Fail) as failure:
            self.read([[]], [False])
        self.assertIn("closed before a read returned its items", str(failure.exception))

    def test_a_menu_that_stays_open_and_unreadable_fails_as_a_failed_read(self) -> None:
        with self.assertRaises(kit.Fail) as failure:
            self.read([[]], [True])
        self.assertIn("a failed read, not an empty menu", str(failure.exception))


if __name__ == "__main__":
    unittest.main()
