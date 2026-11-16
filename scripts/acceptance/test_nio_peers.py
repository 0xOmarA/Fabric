"""The rows' one other client (`nio_peers`): what a device received is what its syncs delivered and, for an event no
sync carried, the room's history paged back to its beginning; a wait finds a message only the history holds and says
so; no rows file starts a peer host of its own. The host process is stood in for: `request` answers as the peer host
does, from a scripted room.

Run: /usr/bin/python3 -B -m unittest test_nio_peers (in scripts/acceptance)
"""

from __future__ import annotations

import sys
import types
import unittest
from pathlib import Path
from typing import Any, Dict, List, Optional
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402
import nio_peers  # noqa: E402
import rowcheck  # noqa: E402

ROOM = "!room:localhost"


def message(event_id: str, body: Optional[str], sender: str = "@alice:localhost", decrypted: bool = False,
            kind: str = "m.room.message") -> Dict[str, Any]:
    return {"event_id": event_id, "sender": sender, "body": body, "decrypted": decrypted, "type": kind}


class FakeHost:
    """A peer host whose device `p1` was delivered `synced` by its syncs and whose room holds `history` (oldest first),
    served `page` events at a time newest first, as `/messages?dir=b` does."""

    def __init__(self, synced: List[Dict[str, Any]], history: List[Dict[str, Any]], page: int = 2):
        self.lock = __import__("threading").Condition()
        self.events = [{"peer": "p1", "event": "room_message", "data": dict(m, room_id=ROOM)} for m in synced]
        self.history = history
        self.page = page
        self.calls: List[Dict[str, Any]] = []
        self.t = types.SimpleNamespace(folder=Path("/private/tmp"))

    def request(self, message: Dict[str, Any], timeout: float) -> Dict[str, Any]:
        self.calls.append(message)
        if message["cmd"] == "sync_once":
            return {"next_batch": "s1", "joined": [ROOM], "invited": []}
        if message["cmd"] == "room_messages":
            start = int(message["args"].get("from") or 0)
            newest_first = list(reversed(self.history))
            chunk = newest_first[start:start + self.page]
            end = str(start + len(chunk)) if start + len(chunk) < len(newest_first) else None
            return {"start": str(start), "end": end, "events": chunk}
        raise AssertionError(f"unexpected command {message['cmd']}")


def device(synced: List[Dict[str, Any]], history: List[Dict[str, Any]], page: int = 2) -> nio_peers.NioPeer:
    user = types.SimpleNamespace(user_id="@bob:localhost")
    return nio_peers.NioPeer(FakeHost(synced, history, page), "p1", user)  # type: ignore[arg-type]


def row() -> Any:
    return types.SimpleNamespace(wait=lambda *a, **k: kit.Row.wait(None, *a, **k))


class History(unittest.TestCase):
    def test_the_history_is_paged_back_to_the_rooms_beginning_oldest_first(self) -> None:
        old = [message(f"$e{i}", f"text {i}") for i in range(7)]
        peer = device([], old, page=2)
        self.assertEqual([e["event_id"] for e in peer.history(ROOM)], [e["event_id"] for e in old])
        self.assertEqual(sum(1 for c in peer.host.calls if c["cmd"] == "room_messages"), 4)

    def test_a_message_no_sync_carried_is_received_from_the_history_and_says_so(self) -> None:
        before_join = message("$old", "sent before the join")
        peer = device([message("$new", "after the join")], [before_join, message("$new", "after the join")])
        got = {m["event_id"]: m["read_from"] for m in peer.received_messages(ROOM)}
        self.assertEqual(got, {"$new": "its sync", "$old": "the room's history"})

    def test_a_wait_finds_a_message_only_the_history_holds(self) -> None:
        peer = device([], [message("$old", "sent before the join")])
        found = peer.wait_text(row(), ROOM, "sent before the join", "@alice:localhost", timeout=1)
        self.assertEqual((found["event_id"], found["read_from"]), ("$old", "the room's history"))

    def test_a_message_neither_the_sync_nor_the_history_holds_is_never_found(self) -> None:
        peer = device([message("$a", "a")], [message("$a", "a")])
        with mock.patch.object(kit.time, "sleep", lambda s: None), \
                mock.patch.object(kit.time, "monotonic", side_effect=__import__("itertools").count(0.0, 0.5)):
            with self.assertRaises(kit.Fail):
                peer.wait_text(row(), ROOM, "never sent", "@alice:localhost", timeout=2)

    def test_named_and_decrypted_reads_include_the_history(self) -> None:
        sealed = message("$s", "secret", decrypted=True)
        peer = device([], [sealed, message("$p", "plain")])
        self.assertEqual([m["event_id"] for m in peer.messages_named(ROOM, "secret")], ["$s"])
        self.assertEqual(peer.decrypted(ROOM), {"$s": "secret"})

    def test_one_event_delivered_twice_by_syncs_is_one_message(self) -> None:
        once = message("$a", "a")
        peer = device([once, once], [once])
        self.assertEqual(len(peer.messages(ROOM)), 1)
        self.assertEqual(len(peer.received_messages(ROOM)), 1)


class OneClass(unittest.TestCase):
    def test_rowcheck_refuses_a_rows_file_that_starts_its_own_peer_host(self) -> None:
        source = 'import subprocess\nsubprocess.Popen(["python3", str(PEERS / "nio" / "peer_host.py")])\n'
        self.assertEqual(len(rowcheck.violations(source, "rows_x.py")), 1)

    def test_no_rows_file_keeps_a_peer_class_of_its_own(self) -> None:
        import ast
        here = Path(__file__).resolve().parent
        own = []
        for path in sorted(here.glob("rows_*.py")):
            for node in ast.parse(path.read_text()).body:
                if isinstance(node, ast.ClassDef) and node.name in ("NioHost", "NioPeer") \
                        and "nio_peers" not in ast.unparse(node):
                    own.append(f"{path.name}:{node.lineno} {node.name}")
        self.assertEqual(own, [])


if __name__ == "__main__":
    unittest.main()
