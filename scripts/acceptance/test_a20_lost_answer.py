"""A20 reads what the forwarder saw of a sign-in whose last answer was lost (`rows_a20.read_exchanges`) and judges each
part (`rows_a20.judge`): the fixed app's single sign-on, OAuth and code sign-in pass; develop's resent token, another
device after Try Again, a refused retry, a kept device left behind and a second session fail. The forwarder's switch
(`TokenProxy.drop_next`) loses the answer of a request the server did, once, and only of a success.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_a20_lost_answer.py
"""

from __future__ import annotations

import json
import socket
import sys
import threading
import unittest
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_a10_b20 as b20  # noqa: E402
import rows_a20 as a20  # noqa: E402


def login(at: float, token: str, device: str, status: int, dropped: bool = False) -> Dict[str, Any]:
    sent = json.dumps({"type": "m.login.token", "token": token, "device_id": device}).encode()
    return {"at": at, "method": "POST", "path": a20.LOGIN, "target": a20.LOGIN, "sent": sent, "status": status,
            "dropped": dropped}


def authorize(at: float, device: str) -> Dict[str, Any]:
    scope = urllib.parse.quote(f"urn:matrix:client:api:* urn:matrix:client:device:{device}")
    return {"at": at, "method": "GET", "path": "/_tuwunel/oidc/authorize", "sent": b"", "status": 200, "dropped": False,
            "target": f"/_tuwunel/oidc/authorize?client_id=x&scope={scope}"}


def token(at: float, grant: str, status: int, code: str = "", dropped: bool = False) -> Dict[str, Any]:
    sent = urllib.parse.urlencode({"grant_type": grant, "code": code, "device_code": "dc"}).encode()
    return {"at": at, "method": "POST", "path": a20.TOKEN, "target": a20.TOKEN, "sent": sent, "status": status,
            "dropped": dropped}


def device_authorization(at: float, device: str) -> Dict[str, Any]:
    sent = urllib.parse.urlencode({"client_id": "x", "scope": f"openid urn:matrix:client:device:{device}"}).encode()
    return {"at": at, "method": "POST", "path": "/_tuwunel/oidc/device", "target": "/_tuwunel/oidc/device", "sent": sent,
            "status": 200, "dropped": False}


CODE = a20.GRANT_TYPES["code"]
OAUTH = a20.GRANT_TYPES["oauth"]


def passing(exchanges: a20.Exchanges) -> a20.Seen:
    device = exchanges.first_device
    return a20.Seen(exchanges, said=True, kept=[device or ""], retried=True, reported=device, kept_after=[],
                    sessions=[device or ""])


class ReadTests(unittest.TestCase):
    def test_single_sign_on_names_its_device_in_each_exchange(self) -> None:
        seen = a20.read_exchanges([login(1, "tok-a", "DEV1", 200, dropped=True), login(2, "tok-b", "DEV1", 200)], "sso")
        self.assertEqual((seen.dropped, seen.first_device, seen.second_device, seen.second_status, seen.repeated),
                         (True, "DEV1", "DEV1", 200, []))

    def test_developments_resent_token_is_read_as_repeated_and_refused(self) -> None:
        seen = a20.read_exchanges([login(1, "tok-a", "DEV1", 200, dropped=True), login(2, "tok-a", "DEV1", 403),
                                   login(5, "tok-b", "DEV2", 200)], "sso")
        self.assertEqual(seen.second_status, 403)
        self.assertEqual(seen.repeated, ["tok-a…"])

    def test_oauth_reads_the_device_from_each_authorisations_scope(self) -> None:
        records = [authorize(1, "DEV9"), token(2, OAUTH, 200, "code-1", dropped=True), authorize(3, "DEV9"),
                   token(4, OAUTH, 200, "code-2")]
        seen = a20.read_exchanges(list(reversed(records)), "oauth")
        self.assertEqual((seen.first_device, seen.second_device, seen.second_status), ("DEV9", "DEV9", 200))

    def test_the_code_sign_in_reads_its_last_poll_and_allows_polling_one_code(self) -> None:
        records = [device_authorization(1, "DEV5"), token(2, CODE, 400), token(3, CODE, 200, dropped=True),
                   token(4, CODE, 400), device_authorization(5, "DEV5"), token(6, CODE, 400), token(7, CODE, 200)]
        seen = a20.read_exchanges(records, "code")
        self.assertEqual((seen.first_device, seen.second_device, seen.second_status, seen.repeated),
                         ("DEV5", "DEV5", 200, []))

    def test_a_password_login_is_no_exchange(self) -> None:
        password = {"at": 1, "method": "POST", "path": a20.LOGIN, "target": a20.LOGIN, "status": 200, "dropped": True,
                    "sent": json.dumps({"type": "m.login.password", "password": "x"}).encode()}
        self.assertFalse(a20.read_exchanges([password], "sso").dropped)


class JudgeTests(unittest.TestCase):
    def test_the_fixed_app_passes(self) -> None:
        seen = a20.read_exchanges([login(1, "tok-a", "DEV1", 200, dropped=True), login(2, "tok-b", "DEV1", 200)], "sso")
        self.assertEqual(a20.judge(passing(seen)), [])

    def test_developments_reading_fails_on_each_point(self) -> None:
        seen = a20.read_exchanges([login(1, "tok-a", "DEV1", 200, dropped=True), login(2, "tok-a", "DEV1", 403),
                                   login(5, "tok-b", "DEV2", 200)], "sso")
        judged = a20.Seen(seen, said=False, forbidden=["That sign-in took too long."], kept=[], retried=False,
                          reported="DEV2", kept_after=[], sessions=["DEV1", "DEV2"])
        problems = " | ".join(a20.judge(judged))
        for words in ("did not say", "another ending's sentence", "more than once", "does not keep", "no Try Again",
                      "answered 403", "reports device DEV2", "lists 2 sessions"):
            self.assertIn(words, problems)

    def test_another_device_after_try_again_fails(self) -> None:
        seen = a20.read_exchanges([login(1, "tok-a", "DEV1", 200, dropped=True), login(2, "tok-b", "DEV2", 200)], "sso")
        judged = passing(seen)
        judged.reported, judged.sessions = "DEV2", ["DEV2"]
        problems = " | ".join(a20.judge(judged))
        self.assertIn("named device DEV2, not the lost attempt's DEV1", problems)

    def test_a_device_still_kept_after_the_sign_in_or_a_sign_in_reported_early_fails(self) -> None:
        seen = a20.read_exchanges([login(1, "tok-a", "DEV1", 200, dropped=True), login(2, "tok-b", "DEV1", 200)], "sso")
        judged = passing(seen)
        judged.kept_after, judged.early_sign_in = ["DEV1"], True
        problems = " | ".join(a20.judge(judged))
        self.assertIn("still keeps DEV1", problems)
        self.assertIn("reported signing in", problems)

    def test_no_lost_answer_says_only_that(self) -> None:
        self.assertEqual(len(a20.judge(a20.Seen(a20.Exchanges()))), 1)


class DropTests(unittest.TestCase):
    """The forwarder in front of a stand-in server that counts the requests it answered."""

    def setUp(self) -> None:
        self.done: List[str] = []
        done = self.done

        class Upstream(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def do_POST(self) -> None:
                self.rfile.read(int(self.headers.get("Content-Length") or 0))
                done.append(self.path)
                # The first poll of the armed path is still pending, as a device code poll before the approval.
                status = 400 if done.count(self.path) == 1 and self.path.endswith("poll") else 200
                body = b'{"ok": true}'
                self.send_response(status)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        self.upstream = ThreadingHTTPServer(("127.0.0.1", 0), Upstream)
        threading.Thread(target=self.upstream.serve_forever, daemon=True).start()

        class Server:
            port = self.upstream.server_address[1]

        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            free = probe.getsockname()[1]
        self.proxy = b20.TokenProxy(Server(), free)  # type: ignore[arg-type]

    def tearDown(self) -> None:
        self.proxy.close()
        self.upstream.shutdown()
        self.upstream.server_close()

    def post(self, path: str) -> int:
        import http.client
        connection = http.client.HTTPConnection("127.0.0.1", self.proxy.port, timeout=10)
        try:
            connection.request("POST", path, body=b"{}", headers={"Content-Type": "application/json"})
            return connection.getresponse().status
        except (http.client.HTTPException, OSError):
            return 0
        finally:
            connection.close()

    def test_the_next_success_is_done_at_the_server_and_its_answer_lost_once(self) -> None:
        self.proxy.drop_next("POST", "/x/poll")
        statuses = [self.post("/x/poll"), self.post("/x/other"), self.post("/x/poll"), self.post("/x/poll")]
        self.assertEqual(statuses, [400, 200, 0, 200])
        self.assertEqual(self.done, ["/x/poll", "/x/other", "/x/poll", "/x/poll"])
        self.assertEqual([r["dropped"] for r in sorted(self.proxy.seen(), key=lambda r: r["at"])], [False, False, True, False])

    def test_unarmed_it_loses_nothing(self) -> None:
        self.assertEqual([self.post("/x/token"), self.post("/x/token")], [200, 200])


if __name__ == "__main__":
    unittest.main()
