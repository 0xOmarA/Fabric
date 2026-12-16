"""A3. Sign in through the browser: legacy single sign-on and OAuth 2.0, both through a stand-in for Google.

The row never opens a browser. The bundle is started with the suite setting that replaces the system browser session
(`ASWebAuthenticationSession`, which on this Mac opens the owner's default browser) with the app's loopback browser
(`FABRIC_SUITE_BROWSER=loopback`): it loads the address the app hands the session, follows the homeserver's redirects
with its own cookies, chooses the stand-in account `FABRIC_SUITE_BROWSER_ACCOUNT` on the provider's page, approves on
tuwunel's OAuth approval page, and hands the callback back exactly as the system session does. It only loads loopback
addresses. Before pressing any browser method the row waits for the app's report that this browser is in place, and
stops without pressing when it is not.

What is real: the bundled app on both sides of that seam (the methods page drawn from the server's answers, the
redirect or authorisation URL it builds, the attempt identifier, state and PKCE, the callback parsing, the token
exchange, the account it creates and syncs), and tuwunel, which brokers to the provider, mints the login token or the
authorisation code and checks what the app sends back. What stands in: Google (`Tests/Peers/sso/identity_provider.py`,
a local OpenID Connect provider) and the system browser session with the person in it. Unproven here: the system
session itself (the consent alert, the default browser, the callback scheme's return, Cancel and quit closing it).

Servers: the row signs in on tuwunel (single sign-on and OAuth through tuwunel's OAuth server) and on Synapse, the
server a company most likely runs, through Synapse's own OpenID Connect sign-in in two set-ups: (a) single sign-on
beside passwords and (b) single sign-on only. Neither whitelists Fabric's redirect, so Synapse shows its "Continue to
your account" page after the provider, as a company server that does not know Fabric would, and the loopback browser
continues on it. `FABRIC_A3_SERVERS` (`tuwunel`, `synapse`, or both, comma-separated; both by default) picks the
servers.

Fold-in note: the runner loads every rows_*.py; this module adds A3 and needs only kit, matrix and steps.
"""

from __future__ import annotations

import hashlib
import hmac
import http.cookiejar
import json
import os
import re
import secrets
import subprocess
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row

PROVIDER = kit.REPO / "Tests" / "Peers" / "sso" / "identity_provider.py"
# The harness's Python: the provider signs its ID tokens with the `cryptography` package, which it has.
PYTHON = kit.TOOLS / "venv" / "bin" / "python"
CLIENT_ID = "fabric-google"
CLIENT_SECRET = "stand-in-google-secret"
# Synapse's client at the stand-in, and Synapse's own Python (scripts/install-synapse.sh).
SYNAPSE_CLIENT_ID = "fabric-synapse"
SYNAPSE_CLIENT_SECRET = "stand-in-synapse-secret"
SYNAPSE_PYTHON = kit.TOOLS / "synapse" / "venv" / "bin" / "python"
# Which servers the row signs in on.
SERVERS_SETTING = "FABRIC_A3_SERVERS"


class StandInGoogle:
    """The stand-in provider process, driven over its JSON lines."""

    def __init__(self, folder: Path):
        self.log_file = open(folder / "identity-provider.log", "w")
        self.process = subprocess.Popen([str(PYTHON), "-I", str(PROVIDER)], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=self.log_file, text=True, start_new_session=True)
        ready = json.loads(self.process.stdout.readline())
        self.base = ready["data"]["base"]
        self.next_id = 0
        self.issuer = self.command("add_issuer", issuer="google", title="Google")["issuer"]
        self.command("add_client", issuer="google", client_id=CLIENT_ID, client_secret=CLIENT_SECRET)
        self.command("add_client", issuer="google", client_id=SYNAPSE_CLIENT_ID, client_secret=SYNAPSE_CLIENT_SECRET)

    def command(self, command_name: str, **arguments: Any) -> Dict[str, Any]:
        self.next_id += 1
        self.process.stdin.write(json.dumps({"id": self.next_id, "cmd": command_name, "args": arguments}) + "\n")
        self.process.stdin.flush()
        answer = json.loads(self.process.stdout.readline())
        if not answer.get("ok"):
            raise kit.SetupError(f"the stand-in provider refused {command_name}: {answer}")
        return answer["result"]

    def add_account(self, localpart: str, given: str, family: str) -> Dict[str, str]:
        account = {"sub": f"sub-{localpart}", "email": f"{localpart}@example.test", "name": f"{given} {family}",
                   "given_name": given, "family_name": family}
        self.command("add_account", issuer="google", **account)
        return account

    def log(self) -> List[Dict[str, Any]]:
        return self.command("log", since=0)["entries"]

    def issued(self) -> List[str]:
        """Every request id and authorization code the provider handed out: each passed through the app's browser."""
        return self.command("issued")["values"]

    def stop(self) -> None:
        if self.process.poll() is None:
            self.process.stdin.close()
            try:
                self.process.wait(5)
            except subprocess.TimeoutExpired:
                self.process.kill()
        self.log_file.close()


class GoogleServer(kit.Server):
    """A tuwunel whose identity provider is the stand-in Google, with no password login; with `oauth`, its OAuth server
    (the Matrix OAuth 2.0 API) also runs and signs people in through the same provider. `client_url` is the address its
    OAuth server names as the client's (its `well_known.client`, from which it builds its endpoints): a forwarder's in
    front of it, so the app's whole OAuth sign-in goes through that forwarder; the server's own by default."""

    def __init__(self, folder: Path, port: int, issuer: str, oauth: bool, client_url: Optional[str] = None):
        super().__init__(folder, port)
        self.issuer = issuer
        self.oauth = oauth
        self.client_url = client_url

    def start(self) -> "GoogleServer":
        self.folder.mkdir(parents=True, exist_ok=True)
        config = self.folder / "tuwunel.toml"
        lines = [
            "[global]", 'server_name = "localhost"', f'database_path = "{self.folder / "db"}"',
            'address = ["127.0.0.1"]', f"port = {self.port}", "allow_registration = true",
            f'registration_token = "{kit.REGISTRATION_TOKEN}"', "allow_federation = false", "allow_encryption = true",
            "grant_admin_to_first_user = false", "create_admin_room = false", "admin_room_notices = false",
            "startup_netburst = false", "media_startup_check = false", "rocksdb_direct_io = false", "argon2_m_cost = 8",
            "argon2_t_cost = 1", "db_pool_workers = 4", "db_pool_max_workers = 8", "rocksdb_parallelism_threads = 2",
            "trusted_servers = []", 'log = "warn"', "log_colors = false", "client_sync_timeout_min = 0",
            "login_with_password = false", "oidc_rc_per_second = 0", "oidc_rc_burst_count = 0",
        ]
        if self.oauth:
            lines += ["", "[global.well_known]", f'client = "{self.client_url or self.url}"']
        lines += [
            "", "[[global.identity_provider]]", 'brand = "google"', 'name = "Google"', f'client_id = "{CLIENT_ID}"',
            f'client_secret = "{CLIENT_SECRET}"', f'issuer_url = "{self.issuer}"',
            f'callback_url = "{self.url}/_matrix/client/unstable/login/sso/callback/{CLIENT_ID}"', "default = true",
        ]
        config.write_text("\n".join(lines) + "\n")
        log = open(self.folder / "tuwunel.log", "w")
        self.process = subprocess.Popen([str(kit.TUWUNEL), "-c", str(config)], stdout=log, stderr=subprocess.STDOUT,
                                        stdin=subprocess.DEVNULL, start_new_session=True)
        try:
            matrix.wait_until_up(self.url, 30)
        except TimeoutError:
            self.stop()
            raise kit.SetupError(f"tuwunel did not start on port {self.port}; see {self.folder / 'tuwunel.log'}") from None
        return self

    def login_as(self, account: Dict[str, str]) -> matrix.User:
        """The row's own sign-in as `account`, independent of the app: the SSO redirect walked over HTTP to a login
        token, exchanged with `m.login.token`. Only loopback addresses are loaded."""
        jar = http.cookiejar.CookieJar(http.cookiejar.DefaultCookiePolicy(secure_protocols=("https", "http")))
        opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar), _Redirects())
        callback = "row.a3:/callback"
        url = (self.url + f"/_matrix/client/v3/login/sso/redirect/{CLIENT_ID}?"
               + urllib.parse.urlencode({"redirectUrl": callback}))
        data: Optional[bytes] = None
        for _ in range(12):
            if not url.startswith("http://127.0.0.1:"):
                break
            try:
                with opener.open(urllib.request.Request(url, data=data)) as answer:
                    page = answer.read().decode()
            except urllib.error.HTTPError as redirect:
                if redirect.code not in (302, 303, 307):
                    raise Fail(f"the row's own sign-in stopped at {redirect.code}: {redirect.read()[:200]!r}")
                url, data = urllib.parse.urljoin(url, redirect.headers["Location"]), None
                continue
            form = re.search(r'<form method="post" action="([^"]+)">((?:(?!</form>).)*name="account" value="'
                             + re.escape(account["sub"]) + r'".*?)</form>', page, re.S)
            if not form:
                raise Fail("the provider's page offers no button for the row's account")
            fields = re.findall(r'<input type="hidden" name="([^"]+)" value="([^"]*)">', form.group(2))
            url = urllib.parse.urljoin(url, form.group(1))
            data = urllib.parse.urlencode(fields + [("decision", "approve")]).encode()
        if not url.startswith(callback):
            raise Fail(f"the row's own sign-in did not end at its callback: {url[:120]}")
        token = urllib.parse.parse_qs(urllib.parse.urlsplit(url).query)["loginToken"][0]
        answer = matrix.request(self.url, "POST", "/_matrix/client/v3/login",
                                body={"type": "m.login.token", "token": token, "initial_device_display_name": "row A3"})
        user = matrix.User(self.url, answer["user_id"], "", answer["access_token"], answer["device_id"])
        return user


class SynapseServer(kit.Server):
    """A Synapse of the row's own whose single sign-on goes to the stand-in Google, configured as the test harness's
    `SynapseConfiguration` configures one (OpenID Connect provider `google`, offered as `oidc-google` named "Google",
    the Matrix user named after the email's local part); with `password` False it offers no password sign-in at all."""

    def __init__(self, folder: Path, port: int, issuer: str, password: bool):
        super().__init__(folder, port)
        self.issuer = issuer
        self.password = password
        self.secret = secrets.token_hex(16)
        self.log = folder / "homeserver.log"

    def start(self) -> "SynapseServer":
        if not SYNAPSE_PYTHON.exists():
            raise kit.SetupError(f"Synapse is not installed at {SYNAPSE_PYTHON}; run scripts/install-synapse.sh")
        self.folder.mkdir(parents=True, exist_ok=True)
        (self.folder / "db").mkdir(exist_ok=True)
        logging = self.folder / "log.yaml"
        logging.write_text(json.dumps({
            "version": 1, "disable_existing_loggers": False,
            "formatters": {"plain": {"format": "%(asctime)s %(name)s %(levelname)s %(message)s"}},
            "handlers": {"file": {"class": "logging.FileHandler", "filename": str(self.log), "formatter": "plain"}},
            "root": {"level": "INFO", "handlers": ["file"]},
        }) + "\n")
        raised = {"per_second": 100000, "burst_count": 100000}
        settings: Dict[str, Any] = {
            "server_name": "localhost", "public_baseurl": self.url + "/",
            "pid_file": str(self.folder / "homeserver.pid"),
            "listeners": [{"port": self.port, "bind_addresses": ["127.0.0.1"], "type": "http", "tls": False,
                           "x_forwarded": False, "resources": [{"names": ["client"], "compress": False}]}],
            "database": {"name": "sqlite3", "args": {"database": str(self.folder / "db" / "homeserver.db")}},
            "log_config": str(logging), "media_store_path": str(self.folder / "media"),
            "signing_key_path": str(self.folder / "db" / "signing.key"),
            "registration_shared_secret": self.secret, "macaroon_secret_key": secrets.token_hex(16),
            "form_secret": secrets.token_hex(16), "report_stats": False, "enable_metrics": False,
            "trusted_key_servers": [], "suppress_key_server_warning": True, "federation_domain_whitelist": [],
            "url_preview_enabled": False, "enable_registration": False,
            "rc_login": {"address": raised, "account": raised, "failed_attempts": raised}, "rc_message": raised,
            "rc_invites": {"per_room": raised, "per_user": raised, "per_issuer": raised}, "rc_room_creation": raised,
            "oidc_providers": [{
                "idp_id": "google", "idp_name": "Google", "idp_brand": "google", "issuer": self.issuer,
                "client_id": SYNAPSE_CLIENT_ID, "client_secret": SYNAPSE_CLIENT_SECRET,
                "scopes": ["openid", "profile", "email"], "skip_verification": True, "discover": True,
                "allow_existing_users": False,
                "user_mapping_provider": {"config": {"subject_claim": "sub",
                                                     "localpart_template": "{{ user.email.split('@')[0] }}",
                                                     "display_name_template": "{{ user.name }}"}},
            }],
        }
        if not self.password:
            settings["password_config"] = {"enabled": False}
        config = self.folder / "homeserver.yaml"
        config.write_text(json.dumps(settings) + "\n")
        command = [str(SYNAPSE_PYTHON), "-I", "-m", "synapse.app.homeserver", "-c", str(config)]
        kit.run(command + ["--generate-keys"], timeout=120)
        output = open(self.folder / "synapse.out", "w")
        self.process = subprocess.Popen(command, stdout=output, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                        start_new_session=True)
        try:
            matrix.wait_until_up(self.url, 120)
        except TimeoutError:
            self.stop()
            raise kit.SetupError(f"Synapse did not start on port {self.port}; see {self.log}") from None
        return self

    def register(self, localpart: str, admin: bool = False) -> matrix.User:
        """Registers `localpart` with the shared secret (Synapse's admin registration), as an admin when `admin`."""
        path = "/_synapse/admin/v1/register"
        nonce = matrix.request(self.url, "GET", path)["nonce"]
        password = "pw-" + secrets.token_hex(8)
        kind = "admin" if admin else "notadmin"
        signed = "\x00".join([nonce, localpart, password, kind]).encode()
        mac = hmac.new(self.secret.encode(), signed, hashlib.sha1).hexdigest()
        answer = matrix.request(self.url, "POST", path, body={"nonce": nonce, "username": localpart, "password": password,
                                                              "admin": admin, "mac": mac})
        user = matrix.User(self.url, answer["user_id"], password, answer["access_token"], answer["device_id"])
        self.users[localpart] = user
        return user

    def callback_pages(self) -> int:
        """How often Synapse answered its OpenID Connect callback with a page (its "Continue to your account" page)
        rather than a redirect, read from its access log."""
        if not self.log.exists():
            return 0
        return len(re.findall(r'\s200 "GET /_synapse/client/oidc/callback\?', self.log.read_text()))


class _Redirects(urllib.request.HTTPRedirectHandler):
    """Hands every redirect back, so the walk follows it with its own cookies and sees the app callback."""

    def redirect_request(self, *arguments: Any, **keywords: Any) -> None:
        return None


def report_events(t: Row, report: Path) -> List[Dict[str, Any]]:
    if not report.exists():
        return []
    return [json.loads(line) for line in report.read_text().splitlines() if line.startswith("{")]


def launch_with_loopback_browser(t: Row, account: Dict[str, str], report: Path) -> kit.App:
    """Launches the row's bundle with the loopback browser for `account`, and returns once the app reported that
    browser in place; a bundle that does not report it is quit before anything could open the system session."""
    app = t.launch(agent=False, extra_env={"FABRIC_SUITE_BROWSER": "loopback",
                                           "FABRIC_SUITE_BROWSER_ACCOUNT": account["sub"],
                                           "FABRIC_APP_REPORT": str(report)})
    try:
        t.wait("the app's report that its browser is the loopback browser",
               lambda: any(e.get("event") == "suiteBrowser" and e.get("browser") == "loopback"
                           for e in report_events(t, report)), 20)
    except Fail:
        app.quit()
        raise Fail("the bundle did not report its loopback browser, so no browser method was pressed; it may be a "
                   "bundle without the suite browser, whose browser method would open the system session")
    t.note("the app reported its loopback browser before any browser method was pressed")
    return app


def continue_to_methods(t: Row, app: kit.App, address: str) -> None:
    app.wait_for("the sign-in page", label="Sign in to Matrix")
    app.ax("focus", "role=AXTextField")
    app.set("role=AXTextField", address)
    app.press("role=AXButton;exact=Continue")
    app.wait_for("the server's sign-in methods", 20, role="AXButton", exact="Google")


def signed_in(t: Row, report: Path) -> Dict[str, Any]:
    return t.wait("the app's report that it signed in",
                  lambda: next((e for e in report_events(t, report) if e.get("event") == "signedIn"), None), 30)


# Needs a lit screen: with no display (`--hidden`, as when the screen is locked) the sign-ins complete, but the window
# does not show the invitation that proves the account syncs (as for A1).
def selected_servers() -> List[str]:
    """The servers `FABRIC_A3_SERVERS` names, both when it names none; an unknown name stops the row before it starts."""
    names = [n.strip() for n in os.environ.get(SERVERS_SETTING, "tuwunel,synapse").split(",") if n.strip()]
    unknown = [n for n in names if n not in ("tuwunel", "synapse")]
    if unknown or not names:
        raise kit.SetupError(f"{SERVERS_SETTING} names {unknown or 'no server'}; use tuwunel, synapse or both")
    return names


# The title says what is proven: the sign-in through the suite's loopback browser. The system browser session the
# owner's Mac uses (ASWebAuthenticationSession, SystemWebAuthSessionStarter.swift) is not driven by any row.
@row("A3", "Sign in through the loopback browser (not the system browser session): single sign-on and OAuth, with a "
           "stand-in for Google", unlocked=True)
def a3(t: Row) -> None:
    servers = selected_servers()
    google = StandInGoogle(t.folder)
    # One leak scan for the row's copy (`kit.LeakScan`, before the first launch): each sign-in's app writes its debug
    # marker while it runs, and the end reads every launch's log back.
    t.leak_scan = kit.LeakScan(t)
    try:
        if "tuwunel" in servers:
            sso(t, google)
            t.new_root()
            oauth(t, google)
            t.new_root()
        if "synapse" in servers:
            synapse_sso(t, google, password=True)
            t.new_root()
            synapse_sso(t, google, password=False)
        endpoints = [(e["endpoint"], e["status"]) for e in google.log() if e["endpoint"] != "discovery"]
        t.check(all(status in (200, 302) for _, status in endpoints),
                f"the stand-in provider answered every request of the sign-ins without an error: {endpoints}")
        issued = google.issued()
        leaks = t.leak_scan.leaks(issued)
        t.check(not leaks, f"no request id or authorization code of the {len(issued)} the provider handed out through "
                           f"the app's browser is in the app's unified log" + (f": FOUND {leaks[:3]}" if leaks else ""))
    finally:
        google.stop()


def synapse_sso(t: Row, google: StandInGoogle, password: bool) -> None:
    """Synapse's own single sign-on through the stand-in Google: (a) beside passwords, (b) as the only way in."""
    setup = "beside passwords" if password else "as the only way in"
    port = t.instance.port_base + (2 if password else 3)
    server = SynapseServer(t.folder / ("synapse-passwords" if password else "synapse-sso-only"), port, google.issuer,
                           password).start()
    t.servers.append(server)
    flows = matrix.request(server.url, "GET", "/_matrix/client/v3/login")["flows"]
    sso_flow = next((f for f in flows if f.get("type") == "m.login.sso"), {})
    t.note(f"Synapse ({setup}) lists the flows {[f.get('type') for f in flows]} and the providers "
           f"{[(p.get('id'), p.get('name')) for p in sso_flow.get('identity_providers', [])]}")
    tag = secrets.token_hex(3)
    ada = google.add_account(f"ada-{tag}", "Ada", "Lovelace")
    report = t.folder / f"report-synapse-{'passwords' if password else 'sso-only'}.jsonl"
    app = launch_with_loopback_browser(t, ada, report)
    continue_to_methods(t, app, server.url)
    buttons = [n["title"] for n in app.tree() if n["role"] == "AXButton" and n.get("title")
               and n["title"] not in ("Back", "Continue", "Create Account…")]
    fields = app.find(subrole="AXSecureTextField") is not None
    if password:
        t.check(fields, f"the methods page of Synapse with passwords offers its password field beside {buttons}")
    else:
        t.check(not fields, f"the methods page of Synapse with single sign-on only offers no password field: {buttons}")
    t.check(buttons.count("Google") == 1, f"the methods page offers the provider by the name Synapse gives it: {buttons}")
    pages = server.callback_pages()
    app.press("role=AXButton;exact=Google")
    line = signed_in(t, report)
    steps.skip_first_run(t, app)
    t.leak_scan.mark()
    user_id = f"@ada-{tag}:localhost"
    t.check(server.callback_pages() == pages + 1,
            "Synapse answered its callback from the provider with its “Continue to your account” page, and the "
            "loopback browser continued on it")
    admin = server.register(f"admin{tag}", admin=True)
    devices = admin.call("GET", f"/_synapse/admin/v2/users/{matrix.quote(user_id)}/devices").get("devices", [])
    listed = {d["device_id"]: d.get("display_name") for d in devices}
    t.check(line.get("deviceId") in listed,
            f"Synapse lists the app's device {line.get('deviceId')} ({listed.get(line.get('deviceId'))}) for {user_id}")
    bob = server.register(f"bob{tag}")
    name = f"Synapse {tag}"
    bob.create_room(name, invite=[user_id])
    steps.wait_shows_anywhere(t, app, name, 30)
    t.note(f"the account syncs on Synapse ({setup}): Bob's invitation to “{name}” shows in the window")
    app.quit()


def sso(t: Row, google: StandInGoogle) -> None:
    server = GoogleServer(t.folder / "server-sso", t.instance.port_base, google.issuer, oauth=False).start()
    t.servers.append(server)
    tag = secrets.token_hex(3)
    ada = google.add_account(f"ada-{tag}", "Ada", "Lovelace")
    report = t.folder / "report-sso.jsonl"
    app = launch_with_loopback_browser(t, ada, report)
    continue_to_methods(t, app, server.url)
    methods = [n for n in app.tree() if n["role"] == "AXButton" and n.get("title") and n["title"] not in
               ("Back", "Create Account…", "Continue")]
    steps.find_absent(app, dict(role="AXButton", exact="Google"), subrole="AXSecureTextField")
    t.note("the methods page of a server without passwords draws its Google button and no password field")
    t.note(f"the methods page draws the buttons {[n['title'] for n in methods]}")
    app.press("role=AXButton;exact=Google")
    line = signed_in(t, report)
    steps.skip_first_run(t, app)
    t.leak_scan.mark()
    user_id = f"@ada-{tag}:localhost"
    t.check(line.get("account") is not None, f"the app reported signing in, device {line.get('deviceId')}")
    own = server.login_as(ada)
    t.check(own.user_id == user_id, f"the row's own sign-in as Ada reaches the same user {own.user_id}")
    devices = {d["device_id"]: d.get("display_name") for d in own.devices()}
    t.check(line.get("deviceId") in devices,
            f"tuwunel lists the app's device {line.get('deviceId')} ({devices.get(line.get('deviceId'))}) for {user_id}")
    bob = server.register(f"bob{tag}")
    name = f"Welcome {tag}"
    bob.create_room(name, invite=[user_id])
    steps.wait_shows_anywhere(t, app, name, 30)
    t.note(f"the account syncs: Bob's invitation to “{name}”, sent after the sign-in, shows in the window")
    app.quit()


def oauth(t: Row, google: StandInGoogle) -> None:
    server = GoogleServer(t.folder / "server-oauth", t.instance.port_base + 1, google.issuer, oauth=True).start()
    t.servers.append(server)
    tag = secrets.token_hex(3)
    grace = google.add_account(f"grace-{tag}", "Grace", "Hopper")
    report = t.folder / "report-oauth.jsonl"
    app = launch_with_loopback_browser(t, grace, report)
    continue_to_methods(t, app, server.url)
    oauth_button = app.find(role="AXButton", label="Continue with 127.0.0.1")
    if not oauth_button:
        raise Fail("the methods page of a server with the OAuth API draws no “Continue with <server>” button")
    t.note(f"the methods page offers “{oauth_button.get('title')}” (OAuth) beside “Google” (single sign-on)")
    app.press(f"role=AXButton;exact={oauth_button['title']}")
    line = signed_in(t, report)
    steps.skip_first_run(t, app)
    t.leak_scan.mark()
    user_id = f"@grace-{tag}:localhost"
    own = server.login_as(grace)
    t.check(own.user_id == user_id, f"the row's own sign-in as Grace reaches the same user {own.user_id}")
    devices = [d["device_id"] for d in own.devices()]
    t.check(line.get("deviceId") in devices,
            f"tuwunel lists the app's OAuth device {line.get('deviceId')}, the device the app put in its scope")
    bob = server.register(f"bob{tag}")
    name = f"After OAuth {tag}"
    bob.create_room(name, invite=[user_id])
    steps.wait_shows_anywhere(t, app, name, 30)
    t.note(f"the OAuth account syncs: Bob's invitation to “{name}” shows in the window")
    app.quit()
