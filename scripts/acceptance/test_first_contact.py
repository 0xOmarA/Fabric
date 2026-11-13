"""The judge of row A12 (rows_first_contact.py): what it counts as a difference of the account and which differences of
the app's one account-data entry it allows.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -t scripts/acceptance -p test_first_contact.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from types import SimpleNamespace

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import rows_first_contact as row  # noqa: E402

MARKERS = "app.fabric.rollback_markers"
ENTRY = {"store_id": "00112233445566778899aabbccddeeff", "watermark": 3, "v": 1}


def context(device: str = "THISMAC", live: set = frozenset({"THISMAC", "PHONE"}), opened: list = ()) -> row.Context:
    account = SimpleNamespace(alice=SimpleNamespace(user_id="@alice:localhost"), rooms={"enc chat": "!enc:localhost"})
    c = row.Context(account)
    c.device, c.live_devices, c.opened = device, set(live), list(opened)
    return c


def judged(before: dict, after: dict, stage: str = "sign-in", c: row.Context = None) -> list:
    c = c or context()
    return [(change["path"], row.allowed_change(change, stage, c)) for change in row.diff(before, after)]


class EmptyMaps(unittest.TestCase):
    def test_an_empty_map_that_gains_its_first_entries_is_no_difference_of_its_own(self) -> None:
        before = {"rooms": {"!enc:localhost": {"account_data": {}, "receipts": {}}}}
        after = {"rooms": {"!enc:localhost": {"account_data": {"m.fully_read": {"event_id": "$e"}},
                                              "receipts": {"$e|m.read|@alice:localhost": {"thread_id": "main"}}}}}

        changes = judged(before, after, stage="rooms", c=context(opened=["!enc:localhost"]))

        self.assertEqual([path[-2:] for path, _ in changes],
                         [("m.fully_read", "event_id"), ("$e|m.read|@alice:localhost", "thread_id")])
        self.assertTrue(all(reason for _, reason in changes), changes)

    def test_a_map_that_loses_its_last_entry_reports_the_entry_alone(self) -> None:
        changes = row.diff({"tags": {"m.favourite": {"order": 0.5}}}, {"tags": {}})

        self.assertEqual([c["path"] for c in changes], [("tags", "m.favourite", "order")])

    def test_an_empty_map_that_appears_or_goes_with_nothing_else_is_still_a_difference(self) -> None:
        self.assertEqual([c["path"] for c in row.diff({}, {"tags": {}})], [("tags",)])
        self.assertEqual([c["path"] for c in row.diff({"tags": {}}, {})], [("tags",)])


class TheMarkerEntry(unittest.TestCase):
    def test_this_macs_first_marker_is_allowed(self) -> None:
        changes = judged({"account_data": {}}, {"account_data": {MARKERS: {"devices": {"THISMAC": ENTRY}}}})

        self.assertEqual(len(changes), 3)
        self.assertTrue(all(reason == "this Mac's own rollback marker" for _, reason in changes), changes)

    def test_another_devices_key_may_not_come_or_change(self) -> None:
        before = {"account_data": {MARKERS: {"devices": {"PHONE": ENTRY}}}}
        changed = {"account_data": {MARKERS: {"devices": {"PHONE": dict(ENTRY, watermark=9)}}}}
        added = {"account_data": {MARKERS: {"devices": {"PHONE": ENTRY, "LAPTOP": ENTRY}}}}

        self.assertEqual([reason for _, reason in judged(before, changed)], [None])
        self.assertEqual({reason for _, reason in judged(before, added)}, {None})

    def test_a_live_devices_key_may_not_go_but_a_gone_devices_may(self) -> None:
        before = {"account_data": {MARKERS: {"devices": {"PHONE": ENTRY, "OLDMAC": ENTRY, "THISMAC": ENTRY}}}}
        after = {"account_data": {MARKERS: {"devices": {"THISMAC": ENTRY}}}}

        reasons = {path[3]: reason for path, reason in judged(before, after)}

        self.assertIsNone(reasons["PHONE"])
        self.assertEqual(reasons["OLDMAC"], "the rollback marker of a device the server no longer lists, dropped")

    def test_an_older_builds_marker_may_only_be_emptied(self) -> None:
        old = "app.fabric.rollback_marker.OLDMAC"
        emptied = judged({"account_data": {old: ENTRY}}, {"account_data": {old: {}}})
        rewritten = judged({"account_data": {old: ENTRY}}, {"account_data": {old: dict(ENTRY, watermark=9)}})

        self.assertTrue(emptied and all(reason == "an older build's rollback marker emptied to {}" for _, reason in emptied))
        self.assertEqual([reason for _, reason in rewritten], [None])

    def test_another_new_account_data_type_still_fails(self) -> None:
        self.assertEqual([reason for _, reason in judged({"account_data": {}}, {"account_data": {"app.fabric.other": {"x": 1}}})],
                         [None])

    def test_the_marker_write_and_an_emptying_write_are_allowed_requests_and_nothing_else_is(self) -> None:
        c = context()
        base = "/_matrix/client/v3/user/@alice:localhost/account_data/"

        def allowed(path: str, sent: object) -> bool:
            return row.own_account_data({"method": "PUT", "path": base + path, "sent": sent}, c)

        self.assertTrue(allowed(MARKERS, {"devices": {"THISMAC": ENTRY}}))
        self.assertTrue(allowed("app.fabric.rollback_marker.OLDMAC", {}))
        self.assertFalse(allowed("app.fabric.rollback_marker.THISMAC", ENTRY))
        self.assertFalse(allowed("app.fabric.other", {}))


if __name__ == "__main__":
    unittest.main()
