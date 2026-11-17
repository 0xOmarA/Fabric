"""A20 judges a sign-in whose last answer was lost (`rows_a20.judge`) and reads the login token a request exchanges
(`LostAnswerProxy.login_token`): the sentence said, no token twice and one session passes; a missing sentence, a token
sent twice, two sessions or another device fail.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_a20_lost_answer.py
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_a20 as a20  # noqa: E402


class JudgeTests(unittest.TestCase):
    def test_the_sentence_one_exchange_each_and_one_session_pass(self) -> None:
        self.assertEqual(a20.judge(["tok-a", "tok-b"], "tok-a", True, ["DEVICE1"], "DEVICE1"), [])

    def test_develops_reading_fails_on_all_three(self) -> None:
        problems = a20.judge(["tok-a", "tok-a", "tok-b"], "tok-a", False, ["DEVICE1", "DEVICE2"], "DEVICE2")
        self.assertEqual(len(problems), 3)
        self.assertIn("did not say", problems[0])
        self.assertIn("more than once", problems[1])
        self.assertIn("lists 2 sessions", problems[2])

    def test_one_session_that_is_not_the_apps_fails(self) -> None:
        problems = a20.judge(["tok-a", "tok-b"], "tok-a", True, ["OTHER"], "DEVICE1")
        self.assertEqual(len(problems), 1)
        self.assertIn("is not the device the app reports", problems[0])

    def test_no_exchange_at_all_fails(self) -> None:
        self.assertIn("dropped no answer", a20.judge([], None, False, [], None)[0])


class TokenTests(unittest.TestCase):
    def test_only_a_login_token_exchange_names_a_token(self) -> None:
        body = json.dumps({"type": "m.login.token", "token": "abc"}).encode()
        self.assertEqual(a20.LostAnswerProxy.login_token("POST", "/_matrix/client/v3/login", body), "abc")
        password = json.dumps({"type": "m.login.password", "password": "x"}).encode()
        self.assertIsNone(a20.LostAnswerProxy.login_token("POST", "/_matrix/client/v3/login", password))
        self.assertIsNone(a20.LostAnswerProxy.login_token("GET", "/_matrix/client/v3/login", b""))


if __name__ == "__main__":
    unittest.main()
