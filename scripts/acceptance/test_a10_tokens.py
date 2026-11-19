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
import threading
import unittest
from pathlib import Path
from typing import Any, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_a10_b20 as a10  # noqa: E402


class Proxy:
    """The row proxy's records: the tokens it saw issued and the requests it forwarded."""

    def __init__(self, issued: List[Dict[str, Any]], requests: List[Dict[str, Any]], open: Optional[Dict[int, Dict[str, Any]]] = None):
        self.issued = issued
        self.requests = requests
        self.open = open or {}
        self.lock = threading.Lock()

    def grants(self, kind: Optional[str] = None, after: float = 0.0) -> List[Dict[str, Any]]:
        return [g for g in self.issued if (kind is None or g["kind"] == kind) and g["at"] > after]

    def seen(self, after: float = 0.0) -> List[Dict[str, Any]]:
        return [r for r in self.requests if r["at"] > after]


def grant(at: float, access: str, kind: str = "refresh", presented: Optional[str] = None) -> Dict[str, Any]:
    """A grant answered at `at` issuing `access` (and the refresh token `r-<access>`)."""
    return {"at": at, "kind": kind, "access": access, "refresh": f"r-{access}", "expires_ms": 40_000, "presented": presented,
            "dates": "doubled"}


def request(
    at: float, token: Optional[str], path: str = "/_matrix/client/v3/sync", status: int = 200, body: bytes = b"", done: Optional[float] = None,
    since: Optional[str] = None,
) -> Dict[str, Any]:
    """A request that arrived at `at` with `token`, answered at `done` (a second later by default)."""
    target = path + (f"?since={since}" if since else "")
    return {"at": at, "done": at + 1 if done is None else done, "method": "GET", "path": path, "target": target, "token": token,
            "status": status, "body": body}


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


class WhyTheAgentsSyncWaitFailed(unittest.TestCase):
    """The words of a failed wait for bob's message (the 2026-11-17 21:23 run: the long poll ended at +30.1 s and nothing
    of the agent finished after it): whether the agent asked for no sync after its last answer, or one is still open."""

    def test_no_sync_after_the_last_answer_is_said_in_capitals(self) -> None:
        proxy = Proxy([], [request(100.1, "f495852e", body=b'{"next_batch":"s42"}', done=130.1)])
        story = a10.sync_story(proxy, 100.0, "$bob")
        self.assertIn("returned next_batch s42 and did not hold the message", story)
        self.assertIn("THE AGENT ASKED FOR NO SYNC AFTER IT", story)

    def test_a_sync_still_open_is_said_with_its_start_and_since(self) -> None:
        waiting = {7: {"at": 130.2, "method": "GET", "path": "/_matrix/client/v3/sync", "target": "/_matrix/client/v3/sync?since=s42",
                       "token": "46642a41"}}
        proxy = Proxy([], [request(100.1, "f495852e", body=b'{"next_batch":"s42"}', done=130.1)], open=waiting)
        story = a10.sync_story(proxy, 100.0, "$bob")
        self.assertIn("the next sync is still open since +30.2 s with since s42", story)
        self.assertEqual(a10.open_requests(proxy, 100.0), [f"+30.2 s GET /_matrix/client/v3/sync {a10.short('46642a41')}"])

    def test_an_answered_next_sync_is_said_with_its_since(self) -> None:
        proxy = Proxy([], [request(100.1, "f495852e", body=b'{"next_batch":"s42"}', done=130.1),
                           request(130.2, "46642a41", since="s42", done=135.0)])
        story = a10.sync_story(proxy, 100.0, "$bob")
        self.assertIn("the last answered sync (+30.2..35.0 s", story)


class AnAgentThatIsGone(unittest.TestCase):
    """The first words of a failed wait when the agent's process or job is gone (2026-11-17 21:25)."""

    class Row:
        def __init__(self, state: Optional[Dict[str, str]]):
            self.state = state

        def agent(self) -> Optional[Dict[str, str]]:
            return self.state

    def test_an_unloaded_job_a_job_without_a_process_and_a_replaced_process_are_said(self) -> None:
        self.assertIn("its job is no longer loaded", a10.agent_gone(self.Row(None), 45740) or "")
        self.assertIn("runs no process", a10.agent_gone(self.Row({"pid": ""}), 45740) or "")
        self.assertIn("now runs pid 50001", a10.agent_gone(self.Row({"pid": "50001"}), 45740) or "")

    def test_the_agent_that_still_runs_is_not_gone(self) -> None:
        self.assertIsNone(a10.agent_gone(self.Row({"pid": "45740"}), 45740))



class BobsMessageAcrossTheRefresh(unittest.TestCase):
    """The syncs of a37558b8ca with the relaunch held 10 s (2026-11-19 02:38, instance 12), times from the refresh: the
    app's poll began on the replaced token at -6.7 s and was answered at +22.8 s with bob's message; the next poll used
    the refreshed token."""

    EVENT = "$bob"

    def sync(self, at: float, done: float, token: str, holds: bool = False, status: int = 200) -> dict:
        return {"at": at, "done": done, "path": "/_matrix/client/v3/sync", "status": status, "token": token,
                "body": (b'{"event_id": "$bob"}' if holds else b"{}")}

    def test_the_poll_begun_on_the_replaced_token_before_the_refresh_counts(self) -> None:
        records = [self.sync(-6.7, 22.8, "old", holds=True), self.sync(22.8, 52.8, "new1")]
        self.assertEqual(a10.message_reached(records, self.EVENT, ["new1"], "old", 0.0)["token"], "old")  # type: ignore[index]

    def test_a_sync_on_a_refreshed_token_counts(self) -> None:
        records = [self.sync(-6.7, 1.0, "old"), self.sync(1.0, 23.0, "new1", holds=True)]
        self.assertEqual(a10.message_reached(records, self.EVENT, ["new1"], "old", 0.0)["token"], "new1")  # type: ignore[index]

    def test_a_poll_begun_on_the_replaced_token_after_the_refresh_or_a_refused_one_does_not(self) -> None:
        late = [self.sync(5.0, 22.8, "old", holds=True)]
        self.assertIsNone(a10.message_reached(late, self.EVENT, ["new1"], "old", 0.0))
        refused = [self.sync(-6.7, 22.8, "old", holds=True, status=401)]
        self.assertIsNone(a10.message_reached(refused, self.EVENT, ["new1"], "old", 0.0))
        other = [self.sync(-6.7, 22.8, "older", holds=True)]
        self.assertIsNone(a10.message_reached(other, self.EVENT, ["new1"], "old", 0.0))

if __name__ == "__main__":
    unittest.main()
