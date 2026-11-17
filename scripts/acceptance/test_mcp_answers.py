"""A connected program counts as approved only when its call SUCCEEDS (`mcp_client.listed_accounts`), and the rows'
probe never asks fast enough to be limited (`mcp_client.ApprovalProbe`).

On 2026-11-17 row K11 reported that a click from another app approved a program: the answer it took for approval was
`rate_limited` ("Too many calls of this kind", retry_after_seconds 1), which carries no request code, and the row polled
list_accounts every 0.25 s. Stand-in answers in the shape the SDK client gives.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_mcp_answers.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import mcp_client  # noqa: E402

ALICE = "@alice:localhost"
RATE_LIMITED = {"is_error": True, "structured": None,
                "content": [{"type": "text", "text": "rate_limited: Too many calls of this kind. Wait retry_after_seconds "
                                                     "and call again."}],
                "meta": {"app.fabric/error": {"code": "rate_limited", "retryable": True, "retry_after_seconds": 3}}}
NOT_APPROVED = {"is_error": True, "content": [{"type": "text", "text": "client_not_approved"}],
                "structured": {"error": {"code": "client_not_approved", "request_code": "ABCD-1234"}}}
LISTED = {"is_error": False, "content": [], "structured": {"accounts": [{"id": ALICE, "kind": "password"}]}}
EMPTY = {"is_error": False, "content": [], "structured": {"accounts": []}}


class Client:
    """Answers list_accounts with `answers` in turn (the last again once they run out) and counts the calls."""

    def __init__(self, answers: List[Dict[str, Any]]) -> None:
        self.answers, self.calls = answers, 0

    def call(self, name: str, arguments: Any = None) -> Dict[str, Any]:
        self.calls += 1
        return self.answers[min(self.calls, len(self.answers)) - 1]


class ListedAccountsTests(unittest.TestCase):
    def test_only_a_success_that_lists_the_account_is_an_approval(self) -> None:
        self.assertEqual(mcp_client.listed_accounts(LISTED, ALICE), LISTED["structured"]["accounts"])
        self.assertIsNone(mcp_client.listed_accounts(RATE_LIMITED))
        self.assertIsNone(mcp_client.listed_accounts(NOT_APPROVED))
        self.assertIsNone(mcp_client.listed_accounts(EMPTY))
        self.assertIsNone(mcp_client.listed_accounts(LISTED, "@carol:localhost"))

    def test_a_rate_limited_answer_names_its_wait(self) -> None:
        self.assertEqual(mcp_client.retry_after(RATE_LIMITED), 3.0)
        self.assertEqual(mcp_client.retry_after(LISTED), 0.0)
        self.assertIn("rate_limited", mcp_client.answer_words(RATE_LIMITED))


class ErrorCodeTests(unittest.TestCase):
    def test_the_code_comes_from_the_error_object_or_the_texts_start(self) -> None:
        self.assertEqual(mcp_client.error_code(RATE_LIMITED), "rate_limited")
        scope = {"is_error": True, "content": [{"type": "text", "text": "scope_insufficient: This app may only read."}]}
        self.assertEqual(mcp_client.error_code(scope), "scope_insufficient")
        self.assertEqual(mcp_client.error_code(LISTED), "")


class ApprovalProbeTests(unittest.TestCase):
    def test_the_probe_waits_the_answers_retry_after_before_it_asks_again(self) -> None:
        client = Client([RATE_LIMITED, LISTED])
        probe = mcp_client.ApprovalProbe(client, ALICE, pace=0.0)
        self.assertIsNone(probe.approved())
        self.assertIsNone(probe.approved())  # within the answer's 3 s: not asked again
        self.assertEqual(client.calls, 1)
        probe.next_call = 0.0  # the wait has passed
        self.assertTrue(probe.approved())
        self.assertEqual(client.calls, 2)
        self.assertEqual(len(probe.answers), 2)


if __name__ == "__main__":
    unittest.main()
