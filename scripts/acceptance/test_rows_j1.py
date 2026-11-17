"""Row J1 reads the unified log until logd shows Fabric's own entries, as J3 waits for the agent's, and says what the log
held of the processes when none comes (`rows_j.fabric_entries`).

On 2026-11-16 J1 failed with "no log entry from Fabric's code in either process (1623 entries in all)" reading once, at
once, while J3 of the same run found the copy's entries: logd writes its store on its own schedule, later on a loaded Mac.
A stand-in row answers the log read with no entry of Fabric's code first and with them on a later read.

On 2026-11-17 J1 failed again with 126 entries of the copy in the log: logd named their executable by the build
product's path (it names an image by the first path it saw its UUID at), so the sender is matched by image UUID.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_rows_j1.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Callable, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402
import rows_j  # noqa: E402

APP_UUID = "DEA84C21-CD71-398F-BF66-FB1046866C85"
SYSTEM = {"eventMessage": "activating connection", "eventType": "logEvent", "messageType": "Default",
          "subsystem": "com.apple.xpc", "senderImagePath": "/usr/lib/system/libxpc.dylib", "processID": 7,
          "senderImageUUID": "CBBC8712-32E8-3581-B565-D4B11037C680", "processImageUUID": APP_UUID}
FABRIC = {"eventMessage": "sync: batch applied", "eventType": "logEvent", "messageType": "Default",
          "subsystem": kit.SUBSYSTEM, "category": "sync",
          "senderImagePath": "/private/tmp/fabric-acceptance/1/apps/x/Fabric.app/Contents/MacOS/Fabric", "processID": 7,
          "senderImageUUID": APP_UUID, "processImageUUID": APP_UUID}
# An entry of the copy as row J1 read it on 2026-11-17: logd names the executable by the first path it saw its UUID at,
# the build product a test had run, not the bundle copy's.
PRODUCT_PATH = "/Users/x/.t3/worktrees/matrix/lead-check/.build/b/out/Products/Debug/Fabric"
FABRIC_AS_PRODUCT = dict(FABRIC, senderImagePath=PRODUCT_PATH, processImagePath=PRODUCT_PATH)


class StoreRow:
    """A row whose log read answers `answers` in turn (the last one again once they run out) and whose wait reads at most
    `reads` times without sleeping."""

    def __init__(self, answers: List[List[Dict[str, Any]]], reads: int = 30) -> None:
        self.answers = answers
        self.reads = reads
        self.predicates: List[str] = []

    def log(self, predicate: str) -> List[Dict[str, Any]]:
        self.predicates.append(predicate)
        index = min(len(self.predicates), len(self.answers)) - 1
        return self.answers[index]

    def wait(self, what: str, predicate: Callable[[], Any], timeout: float, interval: float = 0.25) -> Any:
        for _ in range(self.reads):
            value = predicate()
            if value:
                return value
        raise kit.Fail(f"{what} did not happen within {timeout:g} s")


class FabricEntriesTests(unittest.TestCase):
    def test_entries_the_store_shows_only_on_a_later_read_are_found(self) -> None:
        row = StoreRow([[SYSTEM], [SYSTEM], [SYSTEM, FABRIC]])
        entries = rows_j.fabric_entries(row, [7, 8])
        self.assertEqual(rows_j.own_entries(entries), [FABRIC])
        self.assertEqual(len(row.predicates), 3)
        self.assertEqual(row.predicates[0], "processID == 7 OR processID == 8")

    def test_a_store_that_never_shows_fabrics_entries_fails_naming_what_it_held(self) -> None:
        row = StoreRow([[SYSTEM, SYSTEM]], reads=4)
        with self.assertRaises(kit.Fail) as raised:
            rows_j.fabric_entries(row, [7])
        message = str(raised.exception)
        self.assertIn("2 entries in all", message)
        self.assertIn("com.apple.xpc", message)
        self.assertIn("libxpc.dylib", message)
        self.assertEqual(len(row.predicates), 4)

    def test_signposts_and_other_images_are_not_fabrics_entries(self) -> None:
        signpost = dict(FABRIC, messageType="Signpost")
        self.assertEqual(rows_j.own_entries([SYSTEM, signpost, FABRIC]), [FABRIC])

    def test_the_copys_entries_count_whatever_path_logd_names_its_executable_by(self) -> None:
        self.assertEqual(rows_j.own_entries([SYSTEM, FABRIC_AS_PRODUCT]), [FABRIC_AS_PRODUCT])

    def test_an_image_named_fabric_that_is_not_the_processs_executable_is_not_its_code(self) -> None:
        plugin = dict(FABRIC, senderImageUUID="0A3ABCD4-21BB-3C5F-A5D1-F9E3AEB91F50")
        unnamed = dict(FABRIC, senderImageUUID="", processImageUUID="")
        self.assertEqual(rows_j.own_entries([plugin, unnamed]), [])

    def test_a_failure_says_how_the_subsystems_entries_were_sent(self) -> None:
        stranger = dict(FABRIC, senderImageUUID="0A3ABCD4-21BB-3C5F-A5D1-F9E3AEB91F50")
        row = StoreRow([[SYSTEM, stranger]], reads=2)
        with self.assertRaises(kit.Fail) as raised:
            rows_j.fabric_entries(row, [7])
        self.assertIn("logEvent/Default/other", str(raised.exception))


if __name__ == "__main__":
    unittest.main()
