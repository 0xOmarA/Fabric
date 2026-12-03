"""B21. Third-party identifiers: an email address and a phone number added in Settings and removed again, the
identity server chosen, "Let people find me" turned on and off, and an invitation by email, on Synapse.

tuwunel has no third-party identifiers, so the row runs a Synapse of its own whatever `--server` says, which also lets
`--record` write its result (a run with `--server synapse` is never recorded). Three stand-ins, all written here from the
spec, nothing of Element's:

- a mail sink (`MailSink`): Synapse sends its validation email to it over SMTP on loopback; the row reads the link in
  it and opens it as the person would, by a plain GET;
- a front (`Front`) on the address the app signs in to: it forwards everything to Synapse, except the identity
  service's phone validation (`/_matrix/identity/api/v1/validate/msisdn/…` and `3pid/getValidated3pid`), which it
  answers itself. Synapse is told it is the phone delegate (`account_threepid_delegates.msisdn`), so the "text message"
  is the code the front keeps, and the code page's `submit_url` is on the homeserver's own address and port, the only
  plain-http address the app sends a code to (`ValidationHosts.admits`);
- an identity server (`IdentityServer`) over https on loopback, from identity-service-api.md: registration with an
  OpenID token it checks at Synapse's `/_matrix/federation/v1/openid/userinfo`, no terms, hashed lookups (sha256 and
  none), email validation whose code it keeps instead of mailing it, binds and unbinds, and `store-invite`. Its
  certificate is signed by an authority the row makes for this run in its own folder (`Authority`, openssl); the test
  copy is told to trust that authority for loopback servers only (`FABRIC_SUITE_TRUST`, a file inside its data root,
  read behind the suite gate), and Synapse reaches it with Synapse's own testing switch that skips certificate checks
  (`use_insecure_ssl_client_just_for_testing_do_not_use`) and loopback allowed for identity servers
  (`ip_range_whitelist`). Nothing reads or changes the Mac's trust settings or a keychain.

Checked: Settings › Account information › Add Email or Phone Number › Add Email Address… sends Synapse's validation
email; after its link is opened, Continue (and the password, when Synapse asks) puts the address in the server's
`/account/3pid` and in the card. Then Server settings › Identity server › Other… (the in-app menu step) with the
stand-in's address and Use: the app registers there and the account's `m.identity_server` names it. "Let people find
me by <address>" on the card: the identity server's code typed into the sheet's Code and Continue validate the address
there, Synapse binds it (`/3pid/bind` reaches the stand-in from Synapse with the app's token) and the box reads
checked; unchecked, Synapse unbinds it there and the box reads unchecked. The address's Remove takes it out of the
server and the card. Add Phone Number… likewise with the code the front kept, typed into Code and Verify. Last, a
room's details › Members › Add people with an email address: Synapse asks the stand-in to store the invitation
(`store-invite`, with the app's token), the room holds an `m.room.third_party_invite` with the stand-in's display
name, and the sheet says the invitation went by email. The Add menu, a SwiftUI menu built when its button is pressed,
is picked with the in-app step for such a menu (`App.in_app_built_menu`: the press is performed in the app and the menu
it built is taken at AppKit's pop-up call, the item performed through it, so it never shows); the identity server
pop-up with the in-app menu step.

B32. That an outside assistive client can open the Add menu and read its items, which neither in-app step shows: the
row brings its copy to the front (only in a run the lead started with --may-come-forward, after the Mac was idle long
enough, `notify.forward_refusal`; it gives the front back after), opens the menu through Accessibility as VoiceOver does, reads its two items, and closes it with AXCancel.

Not checked: an identity server's terms (the stand-in has none), and a real email reaching the invited person (the
stand-in keeps the invitation; delivering it is the identity server's work, not the app's).
"""

from __future__ import annotations

import base64
import email
import email.policy
import hashlib
import http.client
import http.server
import json
import re
import secrets
import shutil
import socket
import ssl
import subprocess
import threading
import time
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import notify
import rows_a10_b20 as b20
import rows_a4_a5 as a5
import rows_a16 as a16
import rows_b12 as b12
from rows_d5 import press_path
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


class Authority:
    """A certificate authority of the row's own, made per run with openssl in the row's folder, and a server
    certificate it signed for 127.0.0.1 and localhost. Only the authority's certificate goes into the copy's data root
    (`FABRIC_SUITE_TRUST`); its key stays in the row's folder and dies with it."""

    def __init__(self, folder: Path):
        folder.mkdir(parents=True, exist_ok=True)
        tool = shutil.which("openssl") or "/usr/bin/openssl"
        config = folder / "openssl.cnf"
        config.write_text("[req]\ndistinguished_name = dn\nprompt = no\n[dn]\nCN = Fabric row B21\n"
                          "[authority]\nbasicConstraints = critical,CA:TRUE\nkeyUsage = critical,keyCertSign,cRLSign\n"
                          "subjectKeyIdentifier = hash\n"
                          "[server]\nbasicConstraints = CA:FALSE\nkeyUsage = critical,digitalSignature,keyEncipherment\n"
                          "extendedKeyUsage = serverAuth\nsubjectAltName = IP:127.0.0.1,DNS:localhost\n")
        self.certificate, self.key = folder / "authority.pem", folder / "authority.key"
        self.server_certificate, self.server_key = folder / "server.pem", folder / "server.key"
        request = folder / "server.csr"
        commands = [
            [tool, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-config", str(config), "-extensions",
             "authority", "-subj", f"/CN=Fabric row B21 authority {secrets.token_hex(3)}", "-keyout", str(self.key),
             "-out", str(self.certificate)],
            [tool, "req", "-new", "-newkey", "rsa:2048", "-nodes", "-config", str(config), "-subj", "/CN=127.0.0.1",
             "-keyout", str(self.server_key), "-out", str(request)],
            [tool, "x509", "-req", "-days", "2", "-in", str(request), "-CA", str(self.certificate), "-CAkey", str(self.key),
             "-set_serial", str(secrets.randbits(63)), "-extfile", str(config), "-extensions", "server",
             "-out", str(self.server_certificate)],
        ]
        for command in commands:
            done = subprocess.run(command, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)
            if done.returncode != 0:
                raise kit.SetupError(f"openssl could not make the row's authority: {' '.join(command[:3])}: "
                                     f"{done.stderr.strip()[-300:]}")


class IdentityServer:
    """An identity server over https on 127.0.0.1 (identity-service-api.md, v2), answering from memory. `seen` lists
    every request as "METHOD path" with who sent it (the app or Synapse, by user agent); `codes` the email validation
    codes by address; `bound` the address each user is found by; `invites` what `store-invite` was asked to keep."""

    PREFIX = "/_matrix/identity/v2"

    def __init__(self, t: Row, port: int, authority: Authority, homeserver: str):
        self.port, self.homeserver = port, homeserver
        self.url = f"https://127.0.0.1:{port}"
        self.pepper = secrets.token_hex(8)
        self.tokens: Dict[str, str] = {}
        self.sessions: Dict[str, Dict[str, Any]] = {}
        self.bound: Dict[Tuple[str, str], str] = {}
        self.invites: List[Dict[str, Any]] = []
        self.seen: List[str] = []
        self.public_key = base64.b64encode(secrets.token_bytes(32)).decode().rstrip("=")
        server = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def _handle(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                url = urllib.parse.urlparse(self.path)
                agent = self.headers.get("User-Agent") or ""
                who = "the app" if agent.startswith("Fabric/") else ("Synapse" if "Synapse" in agent else agent[:20] or "?")
                server.seen.append(f"{self.command} {url.path} ({who})")
                bearer = (self.headers.get("Authorization") or "")
                user = server.tokens.get(bearer[7:]) if bearer.startswith("Bearer ") else None
                try:
                    fields = json.loads(body) if body else {}
                except ValueError:
                    fields = {}
                fields.update({k: v[0] for k, v in urllib.parse.parse_qs(url.query).items()})
                status, answer = server.answer(self.command, url.path, fields, user)
                data = json.dumps(answer).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            do_GET = do_POST = do_PUT = do_DELETE = _handle

        class Quiet(http.server.ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                return

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(str(authority.server_certificate), str(authority.server_key))
        self.server.socket = context.wrap_socket(self.server.socket, server_side=True)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    @property
    def name(self) -> str:
        """The server name an `id_server` member carries."""
        return f"127.0.0.1:{self.port}"

    def hashed(self, address: str, medium: str) -> str:
        digest = hashlib.sha256(f"{address} {medium} {self.pepper}".encode()).digest()
        return base64.urlsafe_b64encode(digest).decode().rstrip("=")

    def answer(self, method: str, path: str, fields: Dict[str, Any], user: Optional[str]) -> Tuple[int, Dict[str, Any]]:
        unauthorised = (401, {"errcode": "M_UNAUTHORIZED", "error": "no or unknown token"})
        if path == "/_matrix/identity/versions":
            return 200, {"versions": ["v1.1", "v1.2", "v1.3"]}
        if not path.startswith(self.PREFIX):
            return 404, {"errcode": "M_UNRECOGNIZED", "error": f"no {path}"}
        rest = path[len(self.PREFIX):] or "/"
        if rest == "/":
            return 200, {}
        if rest == "/account/register" and method == "POST":
            # The OpenID token is checked where the spec says: the homeserver's userinfo, which names the user.
            query = urllib.parse.urlencode({"access_token": fields.get("access_token", "")})
            try:
                with urllib.request.urlopen(f"{self.homeserver}/_matrix/federation/v1/openid/userinfo?{query}",
                                            timeout=20) as reply:
                    sub = json.loads(reply.read()).get("sub")
            except (OSError, ValueError):
                sub = None
            if not sub:
                return 401, {"errcode": "M_UNAUTHORIZED", "error": "the homeserver did not vouch for the OpenID token"}
            token = secrets.token_urlsafe(24)
            self.tokens[token] = sub
            return 200, {"token": token}
        if rest == "/terms":
            return 200, {"policies": {}} if method == "GET" else {}
        # Every other v2 call needs the token registration gave, except the public keys and an unbind, which a
        # homeserver signs as a server instead.
        if user is None and not rest.startswith("/pubkey/") and rest != "/3pid/unbind":
            return unauthorised
        if rest == "/account":
            return 200, {"user_id": user}
        if rest == "/account/logout":
            self.tokens = {k: v for k, v in self.tokens.items() if v != user}
            return 200, {}
        if rest == "/hash_details":
            return 200, {"algorithms": ["sha256", "none"], "lookup_pepper": self.pepper}
        if rest == "/lookup":
            if fields.get("pepper") != self.pepper and fields.get("algorithm") == "sha256":
                return 400, {"errcode": "M_INVALID_PEPPER", "error": "wrong pepper", "algorithm": "sha256",
                             "lookup_pepper": self.pepper}
            mappings = {}
            for (address, medium), mxid in self.bound.items():
                key = self.hashed(address, medium) if fields.get("algorithm") == "sha256" else f"{address} {medium}"
                if key in (fields.get("addresses") or []):
                    mappings[key] = mxid
            return 200, {"mappings": mappings}
        if rest == "/validate/email/requestToken":
            secret, address = fields.get("client_secret"), str(fields.get("email", "")).lower()
            sid = next((s for s, v in self.sessions.items() if v["secret"] == secret and v["address"] == address), None)
            sid = sid or secrets.token_hex(8)
            self.sessions.setdefault(sid, {"secret": secret, "address": address, "medium": "email",
                                           "code": f"{secrets.randbelow(900000) + 100000}", "validated": None})
            return 200, {"sid": sid}
        if rest == "/validate/email/submitToken":
            session = self.sessions.get(str(fields.get("sid")))
            if session and session["secret"] == fields.get("client_secret") and session["code"] == str(fields.get("token")):
                session["validated"] = int(time.time() * 1000)
                return 200, {"success": True}
            return 400, {"errcode": "M_INVALID_PARAM", "error": "wrong code", "success": False}
        if rest == "/3pid/getValidated3pid":
            session = self.sessions.get(str(fields.get("sid")))
            if session and session["secret"] == fields.get("client_secret") and session["validated"]:
                return 200, {"medium": session["medium"], "address": session["address"],
                             "validated_at": session["validated"]}
            return 400, {"errcode": "M_SESSION_NOT_VALIDATED", "error": "not validated"}
        if rest == "/3pid/bind" and method == "POST":
            session = self.sessions.get(str(fields.get("sid")))
            if not (session and session["secret"] == fields.get("client_secret") and session["validated"]):
                return 400, {"errcode": "M_SESSION_NOT_VALIDATED", "error": "not validated"}
            mxid = str(fields.get("mxid"))
            self.bound[(session["address"], session["medium"])] = mxid
            now = int(time.time() * 1000)
            return 200, {"address": session["address"], "medium": session["medium"], "mxid": mxid, "not_before": now,
                         "not_after": now + 86_400_000, "ts": now, "signatures": {}}
        if rest == "/3pid/unbind" and method == "POST":
            # Synapse signs an unbind as a server; the stand-in takes the homeserver at its word on loopback.
            threepid = fields.get("threepid") or {}
            key = (str(threepid.get("address", "")).lower(), str(threepid.get("medium", "")))
            if self.bound.get(key) == fields.get("mxid"):
                del self.bound[key]
            return 200, {}
        if rest == "/store-invite" and method == "POST":
            self.invites.append(dict(fields, by=user))
            address = str(fields.get("address", ""))
            local, _, domain = address.partition("@")
            shown = f"{local[:1]}…@{domain[:1]}…"
            return 200, {"token": secrets.token_urlsafe(16), "display_name": shown,
                         "public_keys": [{"public_key": self.public_key,
                                          "key_validity_url": f"{self.url}{self.PREFIX}/pubkey/isvalid"}]}
        if rest in ("/pubkey/isvalid", "/pubkey/ephemeral/isvalid"):
            return 200, {"valid": fields.get("public_key") == self.public_key}
        if rest.startswith("/pubkey/"):
            return 200, {"public_key": self.public_key}
        return 404, {"errcode": "M_UNRECOGNIZED", "error": f"the row's identity server answers no {method} {rest}"}

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


def threepids(user: matrix.User) -> List[Dict[str, Any]]:
    return user.call("GET", "/_matrix/client/v3/account/3pid").get("threepids", [])


def add_menu(t: Row, app: kit.App, item: str) -> None:
    """Add Email or Phone Number › `item`, as an assistive client picks it: the menu button is pressed from a process of
    its own and, while that press is still open, the item is read and pressed in the menu's own window (row A16's
    `open_menu_items` and `press_menu_item`, through the driver's hit test inside it).

    The button is SwiftUI's `Menu`, which runs its menu in a tracking call of its own that the in-app catch of a built
    menu (`MenuBuiltAtPress`, AppKit's pop-up calls) never sees, so that catch found no menu although a person sees
    both items (11-27); and the menu is the child of no window, so the windows' tree never lists it. The press runs
    the menu's nested event loop and does not return while the menu is open; a menu of a copy the driver never
    activates can close by itself about a second after it opened, so a menu that closed before its item was pressed is
    opened again, up to three times. With the in-app driver (a locked screen, where no menu window shows) the in-app
    step is kept. That the menu also opens and reads right for a client while the copy is in front is row B32's."""
    button = t.wait(f"the card's {ADD_MENU} menu, enabled", lambda: next(
        (n for n in app.tree() if kit.named(n, ADD_MENU) and n.get("enabled")), None), 30)
    if t.driver == kit.backends.IN_APP:
        app.in_app_built_menu(f"label={ADD_MENU}", item, f"the {ADD_MENU} menu")
        return
    last = "the menu never opened"
    for _ in range(3):
        press = subprocess.Popen([str(kit.AXDRIVE), "press", str(app.pid), f"path={button['path']}"],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
        try:
            try:
                t.wait(f"the {ADD_MENU} menu to open", lambda: a16.open_menus(app), 10, interval=0.05)
            except Fail:
                continue
            try:
                items = a16.open_menu_items(t, app, ADD_MENU)
            except Fail as failure:
                last = str(failure)
                continue
            titles = [n["title"] for n in items]
            target = next((n for n in items if n["title"] == item), None)
            if target is None or not target.get("enabled", True):
                app.ax("popup-menu", "--cancel", check=False)
                raise Fail(f"the {ADD_MENU} menu offers no enabled item “{item}”; it offered {items}")
            if a16.press_menu_item(t, app, target):
                t.note(f"{ADD_MENU} opened from an outside press, offering {titles}; “{item}” was pressed in it")
                return
            last = f"the menu stayed open after “{item}” was pressed"
        finally:
            if a16.open_menus(app):
                app.ax("popup-menu", "--cancel", check=False)
            try:
                press.wait(15)
            except subprocess.TimeoutExpired:
                press.kill()
    raise Fail(f"choosing “{item}” in the {ADD_MENU} menu: {last}, three times")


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
    from rows_polish_preferences import capture, visible_control
    button = visible_control(t, app, "AXButton", kit.name_of(button))
    capture(app, f"contact-{medium}-before-removal")
    app.press(f"path={button['path']}")
    # A SwiftUI button's name is its description, its title empty; an AppKit button's is its title.
    confirm = next((n for n in app.tree() if n["role"] == "AXButton" and "Remove" in (n.get("title"), n.get("description"))
                    and n.get("enabled")), None)
    if confirm:
        app.press(f"path={confirm['path']}")
    a5.answer_password_stage(t, app, user.password, timeout=10)
    t.wait(f"the server's /account/3pid to drop {address}",
           lambda: not [p for p in threepids(user) if p["medium"] == medium and p["address"] == address], 30)
    t.wait(f"the card to stop showing {shown}", lambda: not steps.shows_anywhere(app, shown), 20)
    t.note(f"{button.get('description') or button.get('title')}: the server's /account/3pid no longer lists {address} and "
           f"the card no longer shows it")


@row("B21", "Third-party identifiers: an email address and a phone number added and removed, the identity server "
            "chosen, Let people find me turned on and off, and an invitation by email", unlocked=True)
def b21(t: Row) -> None:
    base = t.instance.port_base
    synapse_port, mail_port, front_port, identity_port = base + len(t.servers), base + 11, base + 12, base + 13
    sink = MailSink(t, mail_port)
    extra = [
        f'email: {{"smtp_host": "127.0.0.1", "smtp_port": {mail_port}, "notif_from": "Row B21 <noreply@localhost>", '
        f'"enable_tls": false, "require_transport_security": false, "app_name": "Fabric row B21"}}',
        f'account_threepid_delegates: {{"msisdn": "http://127.0.0.1:{front_port}"}}',
        # The address clients reach is the front's: Synapse names its own public_baseurl in the phone code's submit_url
        # (it takes the code and passes it to its delegate), and the app sends a code over plain http only to the
        # address it signed in to (`ValidationHosts.admits`), never to Synapse's port behind the front.
        f'public_baseurl: "http://127.0.0.1:{front_port}/"',
        # The identity server is the row's, on loopback, over https with the row's own certificate: Synapse's testing
        # switch skips the certificate check, and loopback is allowed for identity servers (blocked by default).
        'use_insecure_ssl_client_just_for_testing_do_not_use: true',
        'ip_range_whitelist: ["127.0.0.1"]',
        # The stand-in checks the app's OpenID token at the homeserver's userinfo, which the openid resource serves.
        f'listeners: [{{"port": {synapse_port}, "bind_addresses": ["127.0.0.1"], "type": "http", "tls": false, '
        f'"x_forwarded": false, "resources": [{{"names": ["client", "openid"], "compress": false}}]}}]',
    ]
    server = kit.SynapseServer(t.folder / f"synapse{len(t.servers)}", synapse_port, extra)
    t.servers.append(server.start())
    front = Front(t, front_port, synapse_port)
    authority = Authority(t.folder / "authority")
    identity = IdentityServer(t, identity_port, authority, f"http://127.0.0.1:{synapse_port}")
    trusted = t.root / "trust" / "authority.pem"
    trusted.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(authority.certificate, trusted)
    t.note(f"the row's identity server answers at {identity.url} with a certificate of an authority made for this run; "
           f"the copy trusts that authority for loopback servers only (FABRIC_SUITE_TRUST={trusted})")
    alice = server.register("alice")
    app = t.launch(agent=False, extra_env={"FABRIC_SUITE_TRUST": str(trusted)})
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
            for title in ("Cancel", "Close", "Done"):
                if app.find(role="AXButton", exact=title):
                    app.press(f"role=AXButton;exact={title}")
                    break

    address = f"alice-{secrets.token_hex(3)}@example.org"
    added: List[str] = []

    def email_part() -> None:
        add_menu(t, app, "Add Email Address…")
        app.wait_for("the Email address field", 20, role="AXTextField", label="Email address")
        app.set("role=AXTextField;label=Email address", address)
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
        added.append(address)
        t.note(f"Add Email Address… {address}: Synapse's email came, its link was opened, and the server's "
               f"/account/3pid and the card list the address")

    def identity_part() -> None:
        if address not in added:
            # Add Email Address… failed (the [email] part says why); the address is put on the account through
            # Synapse's admin API instead, so the identity server and Let people find me are still checked.
            admin = server.register_admin(f"admin{secrets.token_hex(2)}")
            admin.call("PUT", f"/_synapse/admin/v2/users/{matrix.quote(alice.user_id)}",
                       {"threepids": [{"medium": "email", "address": address}]})
            t.wait(f"the server's /account/3pid to list {address}",
                   lambda: [p for p in threepids(alice) if p["medium"] == "email" and p["address"] == address], 30)
            b20.open_account_information(t, app, alice)
            try:
                t.wait(f"the card to show {address}", lambda: steps.shows_anywhere(app, address), 30)
            except Fail as failure:
                # Not worked around by relaunching the copy: this part turns green when the app reads the list again.
                raise Fail(f"{failure} — known cause: the app reads the account's email addresses and phone numbers "
                           f"once and not again when Settings opens (the missing fix contacts-on-open), so an address "
                           f"the server gained meanwhile cannot show until the app relaunches") from failure
            added.append(address)
            t.note(f"{address} was put on the account through Synapse's admin API (the [email] part did not add it), "
                   f"and the card shows it")
        choose_identity_server(t, app, alice, identity)
        find_me(t, app, alice, identity, address)

    def remove_email_part() -> None:
        if address not in added:
            raise Fail(f"{address} was never added, so there is nothing to remove")
        b20.open_account_information(t, app, alice)
        remove(t, app, alice, "email", address, address)

    def phone_part() -> None:
        number = f"+44 7700 9{secrets.randbelow(90000) + 10000}"
        add_menu(t, app, "Add Phone Number…")
        app.wait_for("the Phone number field", 20, role="AXTextField", label="Phone number")
        app.set("role=AXTextField;label=Phone number", number)
        press_when_shown(t, app, "Continue")
        session = t.wait("Synapse to ask its phone delegate (the front) for a code",
                         lambda: next(iter(front.sessions.values()), None), 45)
        app.wait_for("the Code field", 20, role="AXTextField", label="Code")
        app.set("role=AXTextField;label=Code", session["code"])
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

    def invitation_part() -> None:
        invite_by_email(t, app, alice, identity)

    part("email", email_part)
    part("identity server and Let people find me", identity_part)
    part("email removed", remove_email_part)
    part("phone", phone_part)
    part("invitation by email", invitation_part)
    t.note(f"the identity server saw: {'; '.join(identity.seen[:40])}")
    t.note("not checked: an identity server's terms (the stand-in has none) and the invitation's email reaching the "
           "invited person (the identity server's work)")
    if failures:
        raise Fail(f"{len(failures)} part(s) failed: " + " ; ".join(failures))


def account_identity_server(user: matrix.User) -> Optional[str]:
    """The `base_url` of the account's `m.identity_server` account data, as the server holds it."""
    try:
        data = user.call("GET", f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/account_data/m.identity_server")
    except matrix.MatrixError:
        return None
    return data.get("base_url")


def choose_identity_server(t: Row, app: kit.App, user: matrix.User, identity: IdentityServer) -> None:
    """Server settings › Identity server › Other… (the in-app menu step), the stand-in's address and Use: the app
    checks it and registers there over https (the copy trusts the row's authority), and the account's
    `m.identity_server` names it."""
    # Settings may have been closed by an earlier part's tidy-up: open the account's pane again, then its tab.
    b20.open_account_information(t, app, user)
    app.wait_for("the account pane's Server settings tab", 20, role="AXButton", exact="Server settings")
    app.press("role=AXButton;exact=Server settings")
    popup = t.wait("the Identity server pop-up", lambda: next(
        (n for n in app.tree() if n["role"] == "AXPopUpButton" and "Identity server" in
         ((n.get("title") or "") + (n.get("description") or ""))), None), 20)
    app.in_app_menu(f"path={popup['path']}", "Other…", "the Identity server pop-up")
    field = t.wait("the Identity Server sheet's address field", lambda: next(
        (n for n in app.tree() if n["role"] == "AXTextField" and "https://" in
         ((n.get("description") or "") + (n.get("placeholder") or "") + (n.get("title") or ""))), None), 20)
    app.set(f"path={field['path']}", identity.url)
    seen = len(identity.seen)
    press_when_shown(t, app, "Use")
    chosen = t.wait("the account's m.identity_server to name the row's identity server",
                    lambda: (lambda u: u if u and identity.name in u else None)(account_identity_server(user)), 45)
    registered = [x for x in identity.seen[seen:] if "/account/register" in x]
    t.check(bool(registered) and bool(identity.tokens),
            f"the app registered at the identity server over https ({'; '.join(identity.seen[seen:seen + 8])}) and "
            f"the homeserver's userinfo vouched for its OpenID token ({sorted(set(identity.tokens.values()))})")
    t.wait("the pop-up to show the identity server", lambda: steps.shows_anywhere(app, identity.name), 20)
    t.note(f"Identity server › Other… {identity.url} › Use: m.identity_server is {chosen}, and the pop-up shows "
           f"{identity.name}")


def find_me_box(app: kit.App, label: str) -> Optional[Dict[str, Any]]:
    """The address's "Let people find me" box: a checkbox whose name ends with `label`, since the card reads each
    address's kind before it ("Email, Let people find me by …", C-284)."""
    return next((n for n in app.tree() if n["role"] == "AXCheckBox"
                 and (kit.name_of(n) == label or kit.name_of(n).endswith(f", {label}"))), None)


def find_me(t: Row, app: kit.App, user: matrix.User, identity: IdentityServer, address: str) -> None:
    """"Let people find me by <address>" on: the identity server's code typed into the sheet and Continue validate the
    address there, Synapse binds it there for the user, and the box reads checked; off: Synapse unbinds it there and
    the box reads unchecked."""
    b20.open_account_information(t, app, user)
    label = f"Let people find me by {address}"
    box = t.wait(f"the box “{label}”", lambda: find_me_box(app, label), 30)
    t.note(f"the box “{label}” reads {box.get('value')!r} before it is pressed")
    from rows_polish_preferences import capture, visible_control
    box = visible_control(t, app, "AXCheckBox", kit.name_of(box))
    capture(app, "contact-discovery-before-binding")
    press_path(t, app, box["path"], label)
    session = t.wait("the app to ask the identity server to validate the address",
                     lambda: next((v for v in identity.sessions.values() if v["address"] == address.lower()), None), 30)
    # The sheet's name is its title, which a label query (the description) does not read.
    t.wait(f"the sheet “Confirm {address}”", lambda: next((n for n in app.tree() if n["role"] in ("AXSheet", "AXWindow")
                                                          and kit.name_of(n) == f"Confirm {address}"), None), 20)
    app.set("role=AXTextField;label=Code", session["code"])
    press_when_shown(t, app, "Continue")
    t.wait("the code to reach the identity server from the app", lambda: session["validated"], 30)
    t.wait("Synapse to bind the address at the identity server",
           lambda: identity.bound.get((address.lower(), "email")) == user.user_id, 45)
    checked = t.wait(f"the box “{label}” to read checked", lambda: (
        lambda n: n if n and str(n.get("value")) in ("1", "True", "true") else None)(find_me_box(app, label)), 30)
    t.note(f"{label}: the identity server's code validated the address, Synapse bound it there for {user.user_id} "
           f"(/3pid/bind from Synapse: {[x for x in identity.seen if '/3pid/bind' in x]}), and the box reads "
           f"{checked.get('value')!r}")
    capture(app, "contact-discovery-bound")
    press_path(t, app, checked["path"], label)
    t.wait("Synapse to unbind the address at the identity server",
           lambda: (address.lower(), "email") not in identity.bound, 45)
    unchecked = t.wait(f"the box “{label}” to read unchecked", lambda: (
        lambda n: n if n and str(n.get("value")) in ("0", "False", "false") else None)(find_me_box(app, label)), 30)
    t.note(f"unchecked: Synapse unbound the address at the identity server "
           f"({[x for x in identity.seen if '/3pid/unbind' in x]}) and the box reads {unchecked.get('value')!r}")


def h_label(node: Dict[str, Any]) -> str:
    return " ".join(node.get(k) or "" for k in ("title", "description")).strip()


def close_settings(t: Row, app: kit.App) -> None:
    """Closes the Settings window when it is open, so a press in the main window is not made while another window of
    the app is in front. The window is found by its pane list ("Settings sections"): its title is the open pane's name,
    so a title check never found it and the invitation's presses went to Settings. Its header's Close (or a close
    button, should it have one) closes it."""
    tree = app.tree()
    for window in (n for n in tree if n["role"] == "AXWindow"):
        inside = [n for n in tree if n["path"].startswith(window["path"] + "/")]
        if not any(h_label(n) == "Settings sections" for n in inside):
            continue
        close = next((n for n in inside if n.get("subrole") == "AXCloseButton"), None) or next(
            (n for n in inside if n["role"] == "AXButton" and h_label(n) == "Close"), None)
        if close is None:
            raise Fail("the Settings window is open and has no Close to press")
        app.press(f"path={close['path']}")
        t.wait("the Settings window to close", lambda: not any(h_label(n) == "Settings sections" for n in app.tree()), 10)
        t.note("the Settings window was closed before the invitation")


def press_once_more(t: Row, app: kit.App, node: Dict[str, Any], what: str) -> None:
    """Presses `node`; an answer that the press could not complete (AXError -25204, the app busy) is noted and the press
    made once more after 2 s; any other refusal fails."""
    result = app.ax("press", f"path={node['path']}", check=False)
    if result.returncode == 0:
        return
    if "-25204" not in result.stderr:
        raise Fail(f"the press on {what} failed: {result.stderr.strip()}")
    t.note(f"the press on {what} answered AXError -25204 (could not complete); pressed once more after 2 s")
    time.sleep(2)
    again = app.ax("press", f"path={node['path']}", check=False)
    if again.returncode != 0:
        raise Fail(f"the press on {what} failed twice: {again.stderr.strip()}")


def invite_by_email(t: Row, app: kit.App, user: matrix.User, identity: IdentityServer) -> None:
    """A room of the user's, its details › Members › Add people with an email address: Synapse asks the identity
    server to store the invitation (with the app's token), the room holds the `m.room.third_party_invite` with its
    display name, and the sheet says the invitation went by email."""
    name = f"B21 invitations {secrets.token_hex(2)}"
    room = user.create_room(name)
    invited = f"carol-{secrets.token_hex(3)}@example.org"
    close_settings(t, app)
    b12.open_conversation(t, app, name)
    tab = b12.show_details(t, app, name, lambda: app.find(role="AXRadioButton", label="Members"), "the details' Members tab")
    press_once_more(t, app, tab, "the details' Members tab")
    add = t.wait("Add people in the Members tab", lambda: next(
        (n for n in app.tree() if h_label(n) == "Add people" and n["role"] in ("AXCell", "AXButton", "AXRow", "AXStaticText")),
        None), 20)
    press_once_more(t, app, add, "Add people")
    field = t.wait("Add people's field", lambda: app.find(role="AXTextField", label="Name or Matrix ID")
                   or app.find(label="Name or Matrix ID"), 20)
    # A comma after the address makes it a chip, as typing the comma does (B10's To field): the sheet's Add is on only
    # while a chip names someone. Its Add is found inside the sheet: the window's composer has an Add of its own (the
    # attachments button, whose menu held Accessibility for 10 s when it was pressed here instead).
    app.set(f"path={field['path']}", invited + ",")
    t.wait(f"the chip of {invited}", lambda: steps.shows_anywhere(app, invited), 10)
    sheet = t.wait("the Add people sheet in the window's tree",
                   lambda: next((n for n in app.tree() if n["role"] == "AXSheet"), None), 10)
    asked = len(identity.invites)
    add = t.wait("the sheet's Add to be enabled", lambda: next(
        (n for n in app.tree() if n["path"].startswith(sheet["path"] + "/") and n["role"] == "AXButton"
         and "Add" in (n.get("title"), n.get("description")) and n.get("enabled")), None), 20)
    app.press(f"path={add['path']}")
    stored = t.wait("Synapse to ask the identity server to store the invitation",
                    lambda: next((i for i in identity.invites[asked:] if i.get("address") == invited), None), 45)
    t.check(stored.get("room_id") == room and stored.get("by") == user.user_id,
            f"store-invite for {invited} names the room {stored.get('room_id')} and came with {stored.get('by')}'s "
            f"identity token (the app's)")
    state = t.wait("the room's m.room.third_party_invite", lambda: [
        e for e in user.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state")
        if e.get("type") == "m.room.third_party_invite"] or None, 30)
    t.wait("the sheet to say the invitation went by email",
           lambda: steps.shows_anywhere(app, "Invitation sent by email"), 20)
    t.note(f"Add people {invited}: store-invite reached the identity server, the room holds "
           f"{len(state)} m.room.third_party_invite (display name {state[0].get('content', {}).get('display_name')!r}), "
           f"and the sheet reads “Invitation sent by email”")
    if app.find(role="AXButton", exact="Done"):
        app.press("role=AXButton;exact=Done")


@row("B32", "An assistive client opens the Add Email or Phone Number menu and reads its items while the app is in front",
     unlocked=True)
def b32(t: Row) -> None:
    refusal = notify.forward_refusal()
    if refusal:
        # Asked before anything is set up; `notify.raise_app` below asks again and refuses the same way.
        raise kit.MayNotComeForward(refusal)
    if t.driver == kit.backends.IN_APP:
        raise kit.Skip("the row is about what an outside assistive client reads; the screen is locked, so there is none")
    server = t.server()
    alice = server.register("alice")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    b20.open_account_information(t, app, alice)
    t.wait(f"the card's {ADD_MENU} menu, enabled", lambda: next(
        (n for n in app.tree() if kit.named(n, ADD_MENU) and n.get("enabled")), None), 30)
    before = notify.raise_app(app.pid)
    t.cleanups.append(lambda: notify.give_back(before))
    t.wait("the app to be frontmost", lambda: notify.int_frontmost() == app.pid, 10)
    t.note(f"the app (pid {app.pid}) was brought to the front (frontmost before: pid {before}); it is given back after")
    result = app.ax("open-menu", f"label={ADD_MENU}", check=False, backend=kit.backends.OUTSIDE)
    lines = [line for line in result.stdout.splitlines() if line.startswith("{")]
    if result.returncode == 3 or not lines:
        raise Fail(f"an outside assistive client opened no {ADD_MENU} menu while the app was in front: "
                   f"{(result.stderr or result.stdout).strip()[:300]}")
    answer = json.loads(lines[-1])
    t.note(f"opened with {answer['opener']} (it answered {answer['answer']}); items {answer['items']}; "
           f"AXCancel answered {answer['cancel']}, closed: {answer['closed']}")
    titles = [item["title"] for item in answer["items"]]
    t.check(titles == ["Add Email Address…", "Add Phone Number…"],
            f"the open menu lists Add Email Address… and Add Phone Number… (it listed {titles})")
    t.check(all(item["enabled"] for item in answer["items"]), f"both items are enabled ({answer['items']})")
    t.check(answer["closed"], "the menu closed on AXCancel")
