"""Row A10's token checks after a take-over (OWNER A10, 2026-11-17): the first request of the process that took the
account over must carry the newest access token the server had issued when that request arrived, read from the proxy's
record at that moment (a refresh between the check's last look and the request is no stale token); a token older than
that is a stale token after the quit and fails as one. Bob's message may come on any of the agent's syncs after the quit
(a long poll keeps the token it was sent with), and a sync answered on a token refreshed after the quit is required on
its own.

No proxy runs here: a stand-in holds the grants and requests the row's proxy would have recorded, on a clock of plain
numbers, so each check runs in milliseconds.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_a10_tokens.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_a10_b20 as a10  # noqa: E402


class Proxy:
    """The row proxy's records: the tokens it saw issued and the requests it forwarded."""

    def __init__(self, issued: List[Dict[str, Any]], requests: List[Dict[str, Any]]):
        self.issued = issued
        self.requests = requests

    def grants(self, kind: Optional[str] = None, after: float = 0.0) -> List[Dict[str, Any]]:
        return [g for g in self.issued if (kind is None or g["kind"] == kind) and g["at"] > after]

    def seen(self, after: float = 0.0) -> List[Dict[str, Any]]:
        return [r for r in self.requests if r["at"] > after]


def grant(at: float, access: str, kind: str = "refresh", presented: Optional[str] = None) -> Dict[str, Any]:
    """A grant answered at `at` issuing `access` (and the refresh token `r-<access>`)."""
    return {"at": at, "kind": kind, "access": access, "refresh": f"r-{access}", "expires_ms": 40_000, "presented": presented,
            "dates": "doubled"}


def request(at: float, token: Optional[str], path: str = "/_matrix/client/v3/sync", status: int = 200, body: bytes = b"") -> Dict[str, Any]:
    """A request that arrived at `at` with `token`."""
    return {"at": at, "done": at + 1, "method": "GET", "path": path, "token": token, "status": status, "body": body}


class FirstRequestAfterTheQuit(unittest.TestCase):
    def test_a_refresh_between_the_last_look_and_the_request_is_the_newest(self) -> None:
        # The rerun of 2026-11-17: the check last saw one token; a refresh issued the next before the first request.
        proxy = Proxy(
            [grant(1, "1ffbe6d6", kind="login"), grant(99.5, "b283b965", presented="r-1ffbe6d6")],
            [request(101.0, "b283b965")])
        standing, words = a10.token_standing(proxy, a10.first_request_after(proxy, 100.0), 100.0)
        self.assertEqual(standing, "newest", words)
        self.assertIn(a10.short("b283b965"), words)
        self.assertIn(f"with the refresh token of {a10.short('1ffbe6d6')}", words)

    def test_a_token_older_than_the_newest_issued_is_stale(self) -> None:
        proxy = Proxy([grant(1, "aaaa1111", kind="login"), grant(20, "bbbb2222", presented="r-aaaa1111")], [request(25, "aaaa1111")])
        standing, words = a10.token_standing(proxy, a10.first_request_after(proxy, 22), 22)
        self.assertEqual(standing, "stale", words)
        self.assertIn(f"the newest the server had issued then: {a10.short('bbbb2222')}", words)

    def test_a_token_the_proxy_never_saw_issued_is_unknown(self) -> None:
        proxy = Proxy([grant(1, "aaaa1111", kind="login")], [request(5, "zzzz9999")])
        standing, _ = a10.token_standing(proxy, a10.first_request_after(proxy, 1), 1)
        self.assertEqual(standing, "unknown")

    def test_the_agents_own_refresh_before_its_first_request_is_the_newest(self) -> None:
        proxy = Proxy(
            [grant(1, "aaaa1111", kind="login"), grant(103.5, "cccc3333", presented="r-aaaa1111")],
            [request(103.4, None, path="/_matrix/client/v3/refresh"), request(104.0, "cccc3333")])
        standing, words = a10.token_standing(proxy, a10.first_request_after(proxy, 100.0), 100.0)
        self.assertEqual(standing, "newest", words)


class BobsMessageAfterTheQuit(unittest.TestCase):
    def test_the_message_on_a_poll_begun_with_the_apps_token_counts_and_a_refreshed_sync_is_required_apart(self) -> None:
        # The gate of 2026-11-17: "+2.0..24.4 s GET /sync 200 d1d35f6f holds the message", then refreshed polls.
        issued = [grant(90, "d1d35f6f"), grant(103.5, "fe61c543", presented="r-d1d35f6f")]
        polls = [request(102.0, "d1d35f6f", body=b'{"event_id":"$bob"}')]
        proxy = Proxy(issued, polls)
        self.assertTrue(a10.synced_any(proxy, "$bob", 100.0))
        self.assertFalse(a10.synced_on_refreshed(proxy, 100.0))
        polls.append(request(124.8, "fe61c543"))
        self.assertTrue(a10.synced_on_refreshed(proxy, 100.0))

    def test_a_poll_before_the_quit_or_a_refused_one_does_not_count(self) -> None:
        proxy = Proxy(
            [grant(90, "d1d35f6f"), grant(103.5, "fe61c543", presented="r-d1d35f6f")],
            [request(99.0, "d1d35f6f", body=b"$bob"), request(110.0, "fe61c543", status=401)])
        self.assertFalse(a10.synced_any(proxy, "$bob", 100.0))
        self.assertFalse(a10.synced_on_refreshed(proxy, 100.0))


if __name__ == "__main__":
    unittest.main()
