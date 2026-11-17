"""Row A10's refresh schedule check (`rows_a10_b20.refresh_schedule`): each token's first refresh comes at half its
lifetime, or, for a token issued without a readable `Date`, within 15 s of the first sync answer of the process that
took the account over after the token was issued. Two rules the design sets and the check broke until 2026-11-16: a
doubled `Date` counts as none (the app reads two dates joined in one value as no date since token-refresh-2), and the
15 s run from the new owner's first sync answer, not from the quit (the new owner cannot refresh before it holds the
store and has synced).

No proxy runs here: a stand-in holds the grants and requests the row's proxy would have recorded, on a clock of plain
numbers, so each check runs in milliseconds.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_a10_schedule.py
"""

from __future__ import annotations

import sys
import threading
import unittest
from pathlib import Path
from typing import Any, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_a10_b20 as a10  # noqa: E402


class Proxy:
    """The row proxy's records: the tokens it saw issued and the requests it forwarded."""

    def __init__(self, issued: List[Dict[str, Any]], requests: List[Dict[str, Any]]):
        self.lock = threading.Lock()
        self.issued = issued
        self.requests = requests

    def seen(self, after: float = 0.0) -> List[Dict[str, Any]]:
        return [r for r in self.requests if r["at"] > after]


def grants(dates: str, refreshed_at: float) -> List[Dict[str, Any]]:
    """A 40 s token issued at 0 with `dates`, and the refresh that replaced it at `refreshed_at`."""
    return [
        {"kind": "refresh", "access": "handed", "refresh": "r1", "presented": "r0", "expires_ms": 40_000, "at": 0.0, "dates": dates},
        {"kind": "refresh", "access": "next", "refresh": "r2", "presented": "r1", "expires_ms": 40_000, "at": refreshed_at,
         "dates": dates},
    ]


def sync_answered(at: float, done: float) -> Dict[str, Any]:
    """A sync request that arrived at `at` and was answered 200 at `done`."""
    return {"at": at, "done": done, "method": "GET", "path": "/_matrix/client/v3/sync", "status": 200, "token": "handed",
            "errcode": None, "body": b""}


class RefreshScheduleTests(unittest.TestCase):
    """The kept run of 2026-11-16: the app quit at 4.5 s; the new owner's first sync answer came at 10.0 s."""

    QUIT = 4.5
    FIRST_SYNC = sync_answered(5.0, 10.0)

    def broken(self, dates: str, refreshed_at: float, requests: Optional[List[Dict[str, Any]]] = None) -> List[str]:
        proxy = Proxy(grants(dates, refreshed_at), [self.FIRST_SYNC] if requests is None else requests)
        return a10.refresh_schedule(proxy, [self.QUIT])

    def test_a_doubled_date_token_refreshed_soon_after_the_new_owners_first_sync_passes(self) -> None:
        # 24.4 s into 40 (outside half-life), 19.9 s after the quit, 14.4 s after the new owner's first sync answer.
        self.assertEqual(self.broken("doubled", 24.4), [])

    def test_the_same_token_refreshed_16_s_after_that_sync_fails(self) -> None:
        found = self.broken("doubled", 26.0)
        self.assertEqual(len(found), 1)
        self.assertIn("16.0 s after its new owner's first sync answer", found[0])

    def test_a_doubled_date_counts_as_none(self) -> None:
        # Within 15 s of the first sync answer, outside half-life: only the exemption of an unreadable Date lets it pass.
        self.assertEqual(self.broken("doubled", 24.4), self.broken("none", 24.4))

    def test_the_patience_runs_from_the_first_sync_answer_not_the_quit(self) -> None:
        # 19.9 s after the quit, 14.4 s after the first sync answer: inside the patience only when it starts at the sync.
        self.assertEqual(self.broken("none", 24.4), [])
        self.assertNotEqual(self.broken("none", 24.4, requests=[sync_answered(4.55, 4.6)]), [])

    def test_a_single_date_token_outside_half_life_fails_whatever_the_take_over(self) -> None:
        self.assertEqual(len(self.broken("single", 24.4)), 1)

    def test_no_sync_answer_counts_the_patience_from_the_take_over(self) -> None:
        self.assertNotEqual(self.broken("none", 24.4, requests=[]), [])
        self.assertEqual(self.broken("none", 18.0, requests=[]), [])


if __name__ == "__main__":
    unittest.main()
