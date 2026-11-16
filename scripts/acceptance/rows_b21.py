"""B21. Third-party identifiers: an email address and a phone number added in Settings and removed again, on Synapse.

tuwunel has no third-party identifiers, so the row runs a Synapse of its own whatever `--server` says, which also lets
`--record` write its result (a run with `--server synapse` is never recorded). Two stand-ins, both written here from the
spec, nothing of Element's:

- a mail sink (`MailSink`): Synapse sends its validation email to it over SMTP on loopback; the row reads the link in
  it and opens it as the person would, by a plain GET;
- a front (`Front`) on the address the app signs in to: it forwards everything to Synapse, except the identity
  service's phone validation (`/_matrix/identity/api/v1/validate/msisdn/…` and `3pid/getValidated3pid`), which it
  answers itself. Synapse is told it is the phone delegate (`account_threepid_delegates.msisdn`), so the "text message"
  is the code the front keeps, and the code page's `submit_url` is on the homeserver's own address and port, the only
  plain-http address the app sends a code to (`ValidationHosts.admits`).

Checked: Settings › Account information › Add Email or Phone Number › Add Email Address… sends Synapse's validation
email; after its link is opened, Continue (and the password, when Synapse asks) puts the address in the server's
`/account/3pid` and in the card; its Remove takes it out of both. The same for Add Phone Number…, with the code the
front kept typed into Code and Verify. The Add menu is picked with the in-app menu step.

Not checked, and why: the identity server setting, "Let people find me" and an invitation by email. Fabric accepts an
identity server only over https (`IdentityServerURL`, "Identity servers must use https.") that the system trusts, and
Synapse reaches one only over https (`id_server_scheme`); a test copy has no setting that lets it trust a certificate of
the row's, and the row may not add one to the Mac's trust.
"""

from __future__ import annotations

import email
import email.policy
import http.client
import http.server
import re
import secrets
import socket
import threading
import time
import urllib.parse
import urllib.request
from typing import Any, Dict, List, Optional

import kit
import matrix
import rows_a10_b20 as b20
import rows_a4_a5 as a5
import steps
from kit import Fail, Row, row

ADD_MENU = "Add Email or Phone Number"
COUNTRY_CODES = {"GB": "44", "US": "1", "QA": "974", "DE": "49", "FR": "33"}


class MailSink:
    """An SMTP server on loopback that accepts every message and keeps it."""

    def __init__(self, t: Row, port: int):
        self.port = port
        self.messages: List[email.message.EmailMessage] = []
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.listener.bind(("127.0.0.1", port))
        self.listener.listen(8)
        threading.Thread(target=self._accept, daemon=True).start()
        t.cleanups.append(self.stop)

    def _accept(self) -> None:
        while True:
            try:
                client, _ = self.listener.accept()
            except OSError:
                return
            threading.Thread(target=self._session, args=(client,), daemon=True).start()

    def _session(self, client: socket.socket) -> None:
        reader = client.makefile("rb")

        def say(line: str) -> None:
            client.sendall((line + "\r\n").encode())

        try:
            say("220 localhost row B21 mail sink")
            while True:
                line = reader.readline().decode(errors="replace").strip()
                if not line:
                    return
                verb = line.split(" ", 1)[0].upper()
                if verb in ("EHLO", "HELO"):
                    say("250 localhost")
                elif verb == "DATA":
                    say("354 end with a dot")
                    data = b""
                    while True:
                        chunk = reader.readline()
                        if not chunk or chunk in (b".\r\n", b".\n"):
                            break
                        data += chunk[1:] if chunk.startswith(b"..") else chunk
                    self.messages.append(email.message_from_bytes(data, policy=email.policy.default))
                    say("250 kept")
                elif verb == "QUIT":
                    say("221 bye")
                    return
                else:
                    say("250 ok")
        except OSError:
            return
        finally:
            client.close()

    def links(self) -> List[str]:
        """Every http link in the plain or HTML text of the kept messages."""
        found: List[str] = []
        for message in self.messages:
            for part in message.walk():
                if part.get_content_maintype() == "text":
                    found += re.findall(r"https?://[^\s\"'<>]+", part.get_content())
        return [link.replace("&amp;", "&") for link in found]

    def stop(self) -> None:
        self.listener.close()


class Front:
    """The address the app signs in to: forwards to Synapse, and answers the identity service's phone validation
    itself (Synapse's msisdn delegate). `codes` holds each session's code by sid; `requests` what Synapse asked."""

    PREFIX = "/_matrix/identity/api/v1/"

    def __init__(self, t: Row, port: int, upstream_port: int):
        self.port, self.upstream_port = port, upstream_port
        self.url = f"http://127.0.0.1:{port}"
        self.sessions: Dict[str, Dict[str, Any]] = {}
        self.requests: List[str] = []
        front = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def _reply(self, status: int, body: Dict[str, Any]) -> None:
                data = __import__("json").dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def _handle(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                path = urllib.parse.urlparse(self.path)
                if path.path.startswith(front.PREFIX):
                    front.requests.append(f"{self.command} {path.path}")
                    self._reply(*front.identity(self.command, path.path[len(front.PREFIX):], path.query, body))
                    return
                upstream = http.client.HTTPConnection("127.0.0.1", front.upstream_port, timeout=120)
                headers = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "connection")}
                upstream.request(self.command, self.path, body=body or None, headers=headers)
                answer = upstream.getresponse()
                data = answer.read()
                self.send_response(answer.status)
                for key, value in answer.getheaders():
                    if key.lower() not in ("transfer-encoding", "connection", "content-length"):
                        self.send_header(key, value)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                upstream.close()

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = _handle

        class Quiet(http.server.ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                return

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    def identity(self, method: str, path: str, query: str, body: bytes) -> tuple:
        """The phone validation of the identity service API (v1 paths, as Synapse calls its delegate)."""
        import json
        fields = json.loads(body or b"{}") if body else {}
        fields.update({k: v[0] for k, v in urllib.parse.parse_qs(query).items()})
        if path == "validate/msisdn/requestToken":
            digits = re.sub(r"\D", "", str(fields.get("phone_number", "")))
            country = str(fields.get("country", "")).upper()
            msisdn = digits if str(fields.get("phone_number", "")).strip().startswith("+") else COUNTRY_CODES.get(country, "") + digits.lstrip("0")
            known = next((s for s, v in self.sessions.items() if v["secret"] == fields.get("client_secret")), None)
            sid = known or secrets.token_hex(8)
            self.sessions.setdefault(sid, {"secret": fields.get("client_secret"), "msisdn": msisdn,
                                           "code": f"{secrets.randbelow(900000) + 100000}", "validated": None})
            return 200, {"sid": sid, "msisdn": msisdn, "intl_fmt": f"+{msisdn}",
                         "submit_url": f"{self.url}{self.PREFIX}validate/msisdn/submitToken"}
        if path == "validate/msisdn/submitToken":
            session = self.sessions.get(str(fields.get("sid")))
            if session and session["secret"] == fields.get("client_secret") and session["code"] == str(fields.get("token")):
                session["validated"] = int(time.time() * 1000)
                return 200, {"success": True}
            return 400, {"errcode": "M_INVALID_PARAM", "error": "wrong code", "success": False}
        if path == "3pid/getValidated3pid":
            session = self.sessions.get(str(fields.get("sid")))
            if session and session["secret"] == fields.get("client_secret") and session["validated"]:
                return 200, {"medium": "msisdn", "address": session["msisdn"], "validated_at": session["validated"]}
            return 400, {"errcode": "M_SESSION_NOT_VALIDATED", "error": "not validated"}
        return 404, {"errcode": "M_UNRECOGNIZED", "error": f"the row's front answers no {path}"}

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


def threepids(user: matrix.User) -> List[Dict[str, Any]]:
    return user.call("GET", "/_matrix/client/v3/account/3pid").get("threepids", [])


def add_menu(t: Row, app: kit.App, item: str) -> None:
    """Add Email or Phone Number › `item`, picked with the in-app menu step."""
    app.wait_for(f"the card's {ADD_MENU} menu", 20, label=ADD_MENU)
    app.in_app_menu(f"label={ADD_MENU}", item, f"the {ADD_MENU} menu")


def press_when_shown(t: Row, app: kit.App, title: str, timeout: float = 20) -> None:
    button = t.wait(f"{title} to be offered and enabled", lambda: next(
        (n for n in app.tree() if n["role"] == "AXButton" and title in (n.get("title"), n.get("description"))
         and n.get("enabled")), None), timeout)
    app.press(f"path={button['path']}")


def finish(t: Row, app: kit.App, user: matrix.User) -> None:
    """Continue on the last page when it shows, then the password when Synapse asks for it."""
    if app.find(role="AXButton", exact="Continue"):
        press_when_shown(t, app, "Continue")
    asked = a5.answer_password_stage(t, app, user.password, timeout=15)
    t.note(f"the add {'asked for the password, which was given' if asked else 'asked for no password'}")


def remove(t: Row, app: kit.App, user: matrix.User, medium: str, address: str, shown: str) -> None:
    """The card's Remove on the row showing `shown`, any confirmation, and the server's list without the address."""
    button = t.wait(f"Remove on the card's row of {shown}", lambda: next(
        (n for n in app.tree() if n["role"] == "AXButton" and (n.get("description") or n.get("title") or "").startswith("Remove ")
         and shown in (n.get("description") or n.get("title") or "")), None), 20)
    app.press(f"path={button['path']}")
    confirm = next((n for n in app.tree() if n["role"] == "AXButton" and n.get("title") == "Remove" and n.get("enabled")), None)
    if confirm:
        app.press(f"path={confirm['path']}")
    a5.answer_password_stage(t, app, user.password, timeout=10)
    t.wait(f"the server's /account/3pid to drop {address}",
           lambda: not [p for p in threepids(user) if p["medium"] == medium and p["address"] == address], 30)
    t.wait(f"the card to stop showing {shown}", lambda: not steps.shows_anywhere(app, shown), 20)
    t.note(f"{button.get('description') or button.get('title')}: the server's /account/3pid no longer lists {address} and "
           f"the card no longer shows it")


@row("B21", "Third-party identifiers: an email address and a phone number added and removed", unlocked=True)
def b21(t: Row) -> None:
    base = t.instance.port_base
    synapse_port, mail_port, front_port = base + len(t.servers), base + 11, base + 12
    sink = MailSink(t, mail_port)
    extra = [
        f'email: {{"smtp_host": "127.0.0.1", "smtp_port": {mail_port}, "notif_from": "Row B21 <noreply@localhost>", '
        f'"enable_tls": false, "require_transport_security": false, "app_name": "Fabric row B21"}}',
        f'account_threepid_delegates: {{"msisdn": "http://127.0.0.1:{front_port}"}}',
    ]
    server = kit.SynapseServer(t.folder / f"synapse{len(t.servers)}", synapse_port, extra)
    t.servers.append(server.start())
    front = Front(t, front_port, synapse_port)
    alice = server.register("alice")
    app = t.launch(agent=False)
    steps.sign_in(t, app, type("Through", (), {"url": front.url})(), alice)
    b20.open_account_information(t, app, alice)
    failures: List[str] = []

    def part(name: str, body: Any) -> None:
        try:
            body()
            t.note(f"[{name}] ok")
        except Fail as failure:
            failures.append(f"[{name}] {failure}")
            t.note(f"[{name}] FAILED: {failure}")
            for title in ("Cancel", "Close"):
                if app.find(role="AXButton", exact=title):
                    app.press(f"role=AXButton;exact={title}")
                    break

    address = f"alice-{secrets.token_hex(3)}@example.org"

    def email_part() -> None:
        add_menu(t, app, "Add Email Address…")
        app.wait_for("the Email address field", 20, label="Email address")
        app.set("label=Email address", address)
        sent = len(sink.messages)
        press_when_shown(t, app, "Continue")
        t.wait("Synapse's validation email at the mail sink", lambda: len(sink.messages) > sent, 60)
        link = t.wait("a validation link in the email", lambda: [l for l in sink.links() if "token" in l and "sid" in l], 10)[0]
        t.wait("the page that asks to open the link", lambda: steps.shows_anywhere(app, "Check your email"), 20)
        with urllib.request.urlopen(link, timeout=30) as answer:
            t.note(f"the email's link answered {answer.status} when opened")
        finish(t, app, alice)
        t.wait(f"the server's /account/3pid to list {address}",
               lambda: [p for p in threepids(alice) if p["medium"] == "email" and p["address"] == address], 45)
        t.wait(f"the card to show {address}", lambda: steps.shows_anywhere(app, address), 20)
        t.note(f"Add Email Address… {address}: Synapse's email came, its link was opened, and the server's "
               f"/account/3pid and the card list the address")
        remove(t, app, alice, "email", address, address)

    def phone_part() -> None:
        number = f"+44 7700 9{secrets.randbelow(90000) + 10000}"
        add_menu(t, app, "Add Phone Number…")
        app.wait_for("the Phone number field", 20, label="Phone number")
        app.set("label=Phone number", number)
        press_when_shown(t, app, "Continue")
        session = t.wait("Synapse to ask its phone delegate (the front) for a code",
                         lambda: next(iter(front.sessions.values()), None), 45)
        app.wait_for("the Code field", 20, label="Code")
        app.set("label=Code", session["code"])
        press_when_shown(t, app, "Verify")
        t.wait("the code to reach the front from the app", lambda: session["validated"], 30)
        finish(t, app, alice)
        msisdn = session["msisdn"]
        t.wait(f"the server's /account/3pid to list {msisdn}",
               lambda: [p for p in threepids(alice) if p["medium"] == "msisdn" and p["address"] == msisdn], 45)
        t.note(f"Add Phone Number… {number}: the code the front kept, typed into Code, validated the number, and the "
               f"server's /account/3pid lists {msisdn} (the front saw: {', '.join(front.requests)})")
        shown = next((x for x in app.texts() if msisdn[-4:] in re.sub(r"\D", "", x)), msisdn[-4:])
        remove(t, app, alice, "msisdn", msisdn, msisdn[-4:] if shown else msisdn)

    part("email", email_part)
    part("phone", phone_part)
    t.note("not checked: the identity server setting, Let people find me and an invitation by email (the row's header "
           "says why)")
    if failures:
        raise Fail(f"{len(failures)} part(s) failed: " + " ; ".join(failures))
