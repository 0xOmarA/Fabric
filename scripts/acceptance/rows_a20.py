"""A20: a sign-in whose last answer was lost says so, and signing in again leaves one session of this Mac at the server
(branch `sign-in-finish-is-single-use`, 87a9d1265; the owner's sign-in is single sign-on, so this is the path he takes).

Single sign-on through the stand-in for Google and the app's loopback browser (row A3's parts), with a proxy in front of
tuwunel that the app signs in through. The proxy lets the app's first `m.login.token` exchange reach the server, which
signs in and makes the session, and then drops the answer (the connection closes with nothing sent back): the app
cannot know whether the sign-in finished. Checked from outside the app:
(a) the page says "Fabric couldn't tell whether the sign-in finished. Sign in again.";
(b) the app never sends the same single-use login token twice (the server accepts it once);
(c) signing in again (the page's Try Again, or the Google button when the page offers none) signs the account in,
    and the server then lists exactly ONE session of this Mac for the account: the one the lost answer made was replaced,
    not left beside the new one (the row's own session for reading the list is not counted).
On develop (1dd22865e) the exchange is sent again after its answer is lost: the second is refused as a used token, so
(a) fails (another failure's sentence), (b) fails, and a session the server made for the lost answer stays beside the
next one, so (c) reads two.
"""

from __future__ import annotations

import json
import secrets
import threading
import urllib.parse
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional

import kit
import rows_sso as sso
import steps
from kit import Fail, Row, row

SENTENCE = "Fabric couldn't tell whether the sign-in finished. Sign in again."


class LostAnswerProxy:
    """The address the app signs in to: forwards everything to the server, and drops the server's answer to the first
    `m.login.token` exchange after forwarding it. `tokens` lists every login token the app exchanged, in order;
    `dropped` is the token whose answer was dropped."""

    def __init__(self, t: Row, upstream_port: int, port: int):
        self.url = f"http://127.0.0.1:{port}"
        self.tokens: List[str] = []
        self.dropped: Optional[str] = None
        self.lock = threading.Lock()
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def forward(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                path = urllib.parse.urlparse(self.path).path
                token = proxy.login_token(self.command, path, body)
                upstream = HTTPConnection("127.0.0.1", upstream_port, timeout=120)
                headers = {k: v for k, v in self.headers.items()
                           if k.lower() not in ("host", "connection", "content-length", "transfer-encoding")}
                if body or self.command in ("POST", "PUT"):
                    headers["Content-Length"] = str(len(body))
                try:
                    upstream.request(self.command, self.path, body=body or None, headers=headers)
                    answer = upstream.getresponse()
                    data = answer.read()
                    status, answer_headers = answer.status, answer.getheaders()
                except OSError as error:
                    data, status, answer_headers = str(error).encode(), 502, []
                finally:
                    upstream.close()
                if token is not None:
                    with proxy.lock:
                        proxy.tokens.append(token)
                        drop = proxy.dropped is None and status == 200
                        if drop:
                            proxy.dropped = token
                    if drop:
                        # The server signed in; its answer never reaches the app.
                        self.close_connection = True
                        return
                try:
                    self.send_response(status)
                    for key, value in answer_headers:
                        if key.lower() not in ("transfer-encoding", "connection", "content-length"):
                            self.send_header(key, value)
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    self.close_connection = True

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = forward

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                return

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    @staticmethod
    def login_token(method: str, path: str, body: bytes) -> Optional[str]:
        """The login token a request exchanges (`POST …/login` with `m.login.token`), or None."""
        if method != "POST" or not path.endswith("/login"):
            return None
        try:
            payload = json.loads(body or b"{}")
        except ValueError:
            return None
        return payload.get("token") if payload.get("type") == "m.login.token" else None

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


def judge(tokens: List[str], dropped: Optional[str], said: bool, sessions: List[str], app_device: Optional[str]) -> List[str]:
    """The problems: (a) the sentence not said; (b) a token sent twice or none dropped; (c) not exactly one session of
    this Mac, the one the app reports."""
    problems: List[str] = []
    if dropped is None:
        problems.append("the proxy dropped no answer: the app never exchanged a login token")
    if not said:
        problems.append(f"the page did not say “{SENTENCE}” after the answer was lost")
    twice = sorted({token[:6] + "…" for token in tokens if tokens.count(token) > 1})
    if twice:
        problems.append(f"the app sent a single-use login token more than once ({len(tokens)} exchanges; repeated: {twice})")
    if len(sessions) != 1:
        problems.append(f"the server lists {len(sessions)} sessions of this Mac for the account ({sessions}), not one")
    elif app_device is not None and sessions[0] != app_device:
        problems.append(f"the one session at the server ({sessions[0]}) is not the device the app reports ({app_device})")
    return problems


@row("A20", "A sign-in whose last answer was lost says so, and signing in again leaves one session of this Mac",
     unlocked=True)
def a20(t: Row) -> None:
    google = sso.StandInGoogle(t.folder)
    t.cleanups.append(google.stop)
    server = sso.GoogleServer(t.folder / "server-sso", t.instance.port_base, google.issuer, oauth=False).start()
    t.servers.append(server)
    proxy = LostAnswerProxy(t, server.port, t.instance.port_base + 8)
    tag = secrets.token_hex(3)
    ada = google.add_account(f"ada-{tag}", "Ada", "Lovelace")
    report = t.folder / "report-sso.jsonl"
    app = sso.launch_with_loopback_browser(t, ada, report)

    class Through:
        url = proxy.url

    sso.continue_to_methods(t, app, Through())
    app.press("role=AXButton;exact=Google")
    t.wait("the app's first login token exchanged, its answer dropped", lambda: proxy.dropped, 60)
    try:
        steps.wait_shows_anywhere(t, app, SENTENCE, 60)
        said = True
    except Fail:
        said = False
    shown = [x for x in app.texts() if "sign" in x.lower()][:6]
    t.note(f"after the lost answer the page says {shown}")

    def again() -> Optional[str]:
        tree = app.tree()
        link = next((n for n in tree if n["role"] in ("AXLink", "AXButton") and kit.named(n, "Try Again")), None)
        return f"path={link['path']};role={link['role']}" if link else None

    retry = again()
    app.press(retry or "role=AXButton;exact=Google")
    line = sso.signed_in(t, report)
    steps.skip_first_run(t, app)
    own = server.login_as(ada)
    sessions = [d["device_id"] for d in own.devices() if d["device_id"] != own.device_id]
    problems = judge(proxy.tokens, proxy.dropped, said, sessions, line.get("deviceId"))
    t.note(f"signed in again through {'the page’s Try Again' if retry else 'the Google button'}: the app exchanged "
           f"{len(proxy.tokens)} login token(s), the first answer dropped; the server lists {sessions} for the account "
           f"besides the row's own session; the app reports device {line.get('deviceId')}")
    if problems:
        raise Fail(" | ".join(problems))
    t.check(True, f"the page said “{SENTENCE}”, no login token was sent twice, and after signing in again the server "
                  f"lists exactly one session of this Mac ({sessions[0]})")
