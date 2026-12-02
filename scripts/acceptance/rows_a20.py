"""A20: a sign-in whose last answer was lost says so, and signing in again on the same device leaves one session of this
Mac at the server (branch `sign-in-finish-is-single-use`, d2de72783; the owner's sign-in is single sign-on).

The app signs in through A10's forwarder (`rows_a10_b20.TokenProxy`) in front of the server, armed with one lost answer
(`drop_next`): the request that spends the sign-in's single-use token reaches the server, which signs in and makes the
session, and the forwarder then closes the connection with nothing sent back. The app cannot know whether the sign-in
finished. Four parts, each on a fresh data root (`FABRIC_PARTS="A20:<part>"` runs one alone):

- single sign-on on tuwunel: the exchange is `POST /_matrix/client/v3/login` (`m.login.token`), naming its device;
- OAuth on tuwunel: the exchange is `POST /_tuwunel/oidc/token` (`authorization_code`); its device is the one the
  authorisation's scope names (`urn:matrix:client:device:<ID>`); tuwunel's OAuth server names the forwarder as the
  client's address, so the whole sign-in goes through it;
- single sign-on on Synapse (passwords beside), as A3's Synapse part;
- the code sign-in on tuwunel (Sign In with Another Device…): the code page shows the QR picture, the code and "Or enter
  the code at <address>"; the row approves the code as the person on their other device would (the code's address
  walked over HTTP: the stand-in for Google's account chooser, then tuwunel's Authorize device page), and the poll that
  carries the tokens is the one lost; the next poll is refused (the code is spent).

Each part checks, from outside the app:
1. the page says "Fabric couldn't tell whether the sign-in finished. Sign in again." and offers Try Again, and never
   "That sign-in took too long.", "The server did not answer in time.", the wrong-password sentence or (the code
   sign-in) "The code expired before it was approved. Start again."; the app reports no sign-in meanwhile;
2. the single-use token or code is sent once; the device the lost attempt named is kept in the copy's
   `sign-in-devices.json`;
3. Try Again's attempt names the SAME device and its exchange is answered 200 (never "already used"); the app reports
   that device signed in, and `sign-in-devices.json` no longer holds it;
4. the server lists exactly one session of the app for the account, that device (the row's own reading session left
   out by its ID; on Synapse through the admin API);
5. the account works: Bob's invitation shows in the window.

On develop (before d2de72783) the exchange is sent again after its answer is lost: the second is refused as a used
token, another failure's sentence shows, and the session the lost answer made stays beside the next one.
"""

from __future__ import annotations

import http.cookiejar
import json
import re
import secrets
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import rows_a10_b20 as b20
import rows_reach_others as ro
import rows_sso as sso
import steps
from kit import Fail, Row, row

SENTENCE = "Fabric couldn't tell whether the sign-in finished. Sign in again."
# Sentences of other endings, which a lost answer must never show.
FORBIDDEN = ("That sign-in took too long.", "The server did not answer in time.", "The user name or password is not right.")
CODE_EXPIRED = "The code expired before it was approved."
LOGIN = "/_matrix/client/v3/login"
TOKEN = "/_tuwunel/oidc/token"
DEVICE_SCOPE = re.compile(r"urn:matrix:(?:client|org\.matrix\.msc2967\.client):device:([A-Za-z0-9._~\-]+)")
ANOTHER_DEVICE = "Sign In with Another Device…"
QR_LABEL = "Sign-in QR code. Or enter the code at "
STAND_IN_MARK = '<meta name="fabric-stand-in" content="identity-provider">'
APPROVAL_MARKS = ("<h1>Authorize application</h1>", "<h1>Authorize device</h1>")
# The grant types of the exchanges a part watches at the OAuth server's token endpoint.
GRANT_TYPES = {"oauth": "authorization_code", "code": "urn:ietf:params:oauth:grant-type:device_code"}


# MARK: What the forwarder saw


def form(data: bytes) -> Dict[str, str]:
    """A form-encoded body's fields (the last value of each)."""
    try:
        return {k: v[-1] for k, v in urllib.parse.parse_qs(data.decode(errors="replace")).items()}
    except ValueError:
        return {}


def body_json(data: bytes) -> Dict[str, Any]:
    try:
        value = json.loads(data or b"{}")
    except ValueError:
        return {}
    return value if isinstance(value, dict) else {}


def named_device(record: Dict[str, Any]) -> Optional[str]:
    """The device a request asks for: a login body's `device_id`, or the device in an OAuth scope (the authorisation's
    address, or a form body such as the device authorisation's)."""
    sent: bytes = record.get("sent") or b""
    device = body_json(sent).get("device_id")
    if isinstance(device, str) and device:
        return device
    for text in (urllib.parse.unquote_plus(record.get("target") or ""), urllib.parse.unquote_plus(sent.decode(errors="replace"))):
        found = DEVICE_SCOPE.search(text)
        if found:
            return found.group(1)
    return None


def is_exchange(record: Dict[str, Any], kind: str) -> bool:
    """Whether `record` is the request of `kind` that spends the sign-in's token: the login token's exchange (single
    sign-on), the authorisation code's (OAuth) or a device code poll (the code sign-in)."""
    if record.get("method") != "POST":
        return False
    if kind == "sso":
        return record.get("path") == LOGIN and body_json(record.get("sent") or b"").get("type") == "m.login.token"
    return record.get("path") == TOKEN and form(record.get("sent") or b"").get("grant_type") == GRANT_TYPES[kind]


def spent(record: Dict[str, Any], kind: str) -> Optional[str]:
    """The single-use secret an exchange spends (a login token, an authorisation code); None for a device code poll,
    which polls with the same code until it is answered."""
    if kind == "sso":
        return body_json(record.get("sent") or b"").get("token")
    if kind == "oauth":
        return form(record.get("sent") or b"").get("code")
    return None


@dataclass
class Exchanges:
    """What the forwarder saw of one part's attempts."""
    dropped: bool = False
    first_device: Optional[str] = None
    second_device: Optional[str] = None
    second_status: Optional[int] = None
    repeated: List[str] = field(default_factory=list)
    count: int = 0


def read_exchanges(records: List[Dict[str, Any]], kind: str) -> Exchanges:
    """The lost exchange and the attempt after it, from the forwarder's records of one part (in arrival order): the
    device the lost attempt named (the last one named up to its exchange), the device the next attempt named and the
    status of its exchange (single sign-on and OAuth: the first exchange after the lost one; the code sign-in: the last
    poll), and every single-use secret sent more than once."""
    ordered = sorted(records, key=lambda r: r["at"])
    exchanges = [r for r in ordered if is_exchange(r, kind)]
    seen = Exchanges(count=len(exchanges))
    secrets_sent = [s for s in (spent(r, kind) for r in exchanges) if s]
    seen.repeated = sorted({s[:6] + "…" for s in secrets_sent if secrets_sent.count(s) > 1})
    lost = next((r for r in exchanges if r.get("dropped")), None)
    if lost is None:
        return seen
    seen.dropped = True
    lost_at = ordered.index(lost)
    named = [d for d in (named_device(r) for r in ordered[:lost_at + 1]) if d]
    seen.first_device = named[-1] if named else None
    after = [r for r in exchanges if r["at"] > lost["at"]]
    if not after:
        return seen
    retry = after[-1] if kind == "code" else after[0]
    retry_at = ordered.index(retry)
    named = [d for d in (named_device(r) for r in ordered[lost_at + 1:retry_at + 1]) if d]
    seen.second_device = named[-1] if named else None
    seen.second_status = retry.get("status")
    return seen


# MARK: The judgement


@dataclass
class Seen:
    """Everything one part read, for `judge`."""
    exchanges: Exchanges
    said: bool = False
    forbidden: List[str] = field(default_factory=list)
    early_sign_in: bool = False
    kept: List[str] = field(default_factory=list)
    retried: bool = False
    reported: Optional[str] = None
    kept_after: List[str] = field(default_factory=list)
    sessions: List[str] = field(default_factory=list)


def judge(seen: Seen) -> List[str]:
    """The problems of one part (the module's points 1 to 4)."""
    x = seen.exchanges
    if not x.dropped:
        return ["the forwarder dropped no answer: no exchange of the sign-in's token reached it with a success"]
    problems: List[str] = []
    if not seen.said:
        problems.append(f"the page did not say “{SENTENCE}” after the answer was lost")
    if seen.forbidden:
        problems.append(f"the page showed another ending's sentence: {seen.forbidden}")
    if seen.early_sign_in:
        problems.append("the app reported signing in although the answer never reached it")
    if x.repeated:
        problems.append(f"the app sent a single-use token or code more than once ({x.count} exchanges; repeated: {x.repeated})")
    if x.first_device is None:
        problems.append("the lost attempt named no device")
    elif x.first_device not in seen.kept:
        problems.append(f"the copy's sign-in-devices.json does not keep the lost attempt's device {x.first_device} ({seen.kept})")
    if not seen.retried:
        problems.append("the page offered no Try Again after the lost answer")
    if x.second_device != x.first_device:
        problems.append(f"the attempt after Try Again named device {x.second_device}, not the lost attempt's {x.first_device}")
    if x.second_status != 200:
        problems.append(f"the exchange after Try Again was answered {x.second_status}, not 200")
    if seen.reported != x.first_device:
        problems.append(f"the app reports device {seen.reported} signed in, not the lost attempt's {x.first_device}")
    if x.first_device is not None and x.first_device in seen.kept_after:
        problems.append(f"sign-in-devices.json still keeps {x.first_device} after the sign-in finished")
    if len(seen.sessions) != 1:
        problems.append(f"the server lists {len(seen.sessions)} sessions of the app for the account ({seen.sessions}), not one")
    elif seen.sessions[0] != x.first_device:
        problems.append(f"the one session at the server ({seen.sessions[0]}) is not the lost attempt's device {x.first_device}")
    return problems


# MARK: The person's other device


class _Redirects(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *arguments: Any, **keywords: Any) -> None:
        return None


def hidden_fields(markup: str) -> List[Tuple[str, str]]:
    return [(n, v.replace("&amp;", "&").replace("&quot;", '"'))
            for n, v in re.findall(r'<input type="hidden" name="([^"]+)" value="([^"]*)">', markup)]


def approve_code(url: str, account: Dict[str, str]) -> str:
    """Approves a sign-in code as the person on their other device: loads the code's address, follows redirects with
    its own cookies, chooses `account` on the stand-in for Google's chooser and Approve on tuwunel's Authorize device
    page. Only loopback addresses are loaded. Returns the page it ended on, shortened."""
    jar = http.cookiejar.CookieJar(http.cookiejar.DefaultCookiePolicy(secure_protocols=("https", "http")))
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar), _Redirects())
    data: Optional[bytes] = None
    page = ""
    for _ in range(16):
        if not url.startswith("http://127.0.0.1:"):
            raise Fail(f"the code's approval left the loopback address: {url[:120]}")
        try:
            with opener.open(urllib.request.Request(url, data=data)) as answer:
                page = answer.read().decode(errors="replace")
        except urllib.error.HTTPError as redirect:
            if redirect.code not in (301, 302, 303, 307):
                raise Fail(f"the code's approval stopped at {redirect.code}: {redirect.read()[:200]!r}")
            url, data = urllib.parse.urljoin(url, redirect.headers["Location"]), None
            continue
        forms = re.findall(r'<form method="(?:post|POST)" action="([^"]+)">(.*?)</form>', page, re.S)
        if STAND_IN_MARK in page:
            chosen = next((f for f in forms if f'name="account" value="{account["sub"]}"' in f[1]), None)
            if chosen is None:
                raise Fail("the stand-in provider's page offers no button for the row's account")
            url, data = urllib.parse.urljoin(url, chosen[0]), urllib.parse.urlencode(
                hidden_fields(chosen[1]) + [("decision", "approve")]).encode()
        elif any(mark in page for mark in APPROVAL_MARKS) and 'value="approve"' in page and forms:
            url, data = urllib.parse.urljoin(url, forms[0][0]), urllib.parse.urlencode(
                hidden_fields(forms[0][1]) + [("action", "approve")]).encode()
        else:
            return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", page)).strip()[:160]
    raise Fail("the code's approval went through more than 16 pages")


# MARK: The parts


def kept_devices(t: Row) -> List[str]:
    """The device IDs the copy keeps for its next sign-in (`sign-in-devices.json` in its data root)."""
    file = t.root / "sign-in-devices.json"
    try:
        return [str(v) for v in json.loads(file.read_text()).values()]
    except (OSError, ValueError, AttributeError):
        return []


def try_again(app: kit.App) -> Optional[str]:
    """The page's Try Again, as a driver query; None when it offers none."""
    node = next((n for n in app.tree() if n["role"] in ("AXButton", "AXLink") and kit.named(n, "Try Again")), None)
    return f"path={node['path']};role={node['role']}" if node else None


class Part:
    """One part's sign-in: the forwarder's records since it started, the copy and its report."""

    def __init__(self, t: Row, proxy: b20.TokenProxy, kind: str, report_name: str):
        self.t, self.proxy, self.kind = t, proxy, kind
        self.since = proxy.seen()[-1]["at"] if proxy.seen() else 0.0
        self.report = t.folder / report_name
        self.seen = Seen(Exchanges())

    def records(self) -> List[Dict[str, Any]]:
        return self.proxy.seen(after=self.since)

    def lost(self) -> Optional[Dict[str, Any]]:
        return next((r for r in self.records() if r.get("dropped") and is_exchange(r, self.kind)), None)

    def after_loss(self, app: kit.App, forbidden: Tuple[str, ...] = FORBIDDEN) -> None:
        """Points 1 and 2: the sentence, no other ending's, no sign-in reported, the device kept."""
        t = self.t
        t.wait("the sign-in's exchange answered at the server, its answer dropped", self.lost, 90)
        try:
            steps.wait_shows_anywhere(t, app, SENTENCE, 60)
            self.seen.said = True
        except Fail:
            self.seen.said = False
        texts = app.texts()
        self.seen.forbidden = [s for s in forbidden if any(s in x for x in texts)]
        self.seen.early_sign_in = any(e.get("event") == "signedIn" for e in sso.report_events(t, self.report))
        self.seen.kept = kept_devices(t)
        t.note(f"after the lost answer the page says {[x for x in texts if 'sign' in x.lower() or 'code' in x.lower()][:6]}; "
               f"sign-in-devices.json keeps {self.seen.kept}")

    def again(self, app: kit.App, otherwise: str) -> None:
        """Presses the page's Try Again (or `otherwise` when it offers none, so the rest is still read)."""
        retry = try_again(app)
        self.seen.retried = retry is not None
        app.press(retry or otherwise)

    def finish(self, app: kit.App, sessions: List[str]) -> List[str]:
        """Points 3 and 4 once the app reports its sign-in, and the problems."""
        t = self.t
        self.seen.kept_after = kept_devices(t)
        self.seen.sessions = sessions
        self.seen.exchanges = read_exchanges(self.records(), self.kind)
        x = self.seen.exchanges
        t.note(f"the forwarder saw {x.count} exchange(s): the lost attempt named {x.first_device}, the attempt after Try "
               f"Again named {x.second_device} and was answered {x.second_status}; the app reports {self.seen.reported}; "
               f"sign-in-devices.json then keeps {self.seen.kept_after}; the server lists {sessions}")
        return judge(self.seen)


def account_works(t: Row, app: kit.App, server: kit.Server, user_id: str, tag: str) -> None:
    """Point 5: Bob's invitation, sent after the sign-in, shows in the window."""
    bob = server.register(f"bob{tag}")
    name = f"After the lost answer {tag}"
    bob.create_room(name, invite=[user_id])
    steps.wait_shows_anywhere(t, app, name, 30)
    t.note(f"the account syncs: Bob's invitation to “{name}” shows in the window")


def browser_part(t: Row, kind: str, server: kit.Server, proxy: b20.TokenProxy, google: sso.StandInGoogle,
                 method: Callable[[kit.App], str], path: str, sessions_of: Callable[[Dict[str, str], str], List[str]],
                 report_name: str) -> None:
    """A browser sign-in (single sign-on or OAuth) whose exchange's answer is lost, then Try Again."""
    tag = secrets.token_hex(3)
    ada = google.add_account(f"ada-{tag}", "Ada", "Lovelace")
    user_id = f"@ada-{tag}:localhost"
    part = Part(t, proxy, kind, report_name)
    proxy.drop_next("POST", path)
    app = sso.launch_with_loopback_browser(t, ada, part.report)
    try:
        sso.continue_to_methods(t, app, endpoint(proxy.url))
        pressed = method(app)
        app.press(pressed)
        part.after_loss(app)
        part.again(app, pressed)
        line = sso.signed_in(t, part.report)
        part.seen.reported = line.get("deviceId")
        steps.skip_first_run(t, app)
        problems = part.finish(app, sessions_of(ada, user_id))
        account_works(t, app, server, user_id, tag)
    finally:
        app.quit()
    if problems:
        raise Fail(" | ".join(problems))
    t.note(f"the page said the end was unknown, Try Again signed in on the same device {part.seen.reported}, and the "
           f"server lists that one session")


def endpoint(url: str) -> Any:
    """An object with `url`, as `continue_to_methods` takes a server."""
    class Endpoint:
        pass
    endpoint = Endpoint()
    endpoint.url = url  # type: ignore[attr-defined]
    return endpoint


def tuwunel_sessions(server: sso.GoogleServer) -> Callable[[Dict[str, str], str], List[str]]:
    def sessions(account: Dict[str, str], user_id: str) -> List[str]:
        own = server.login_as(account)
        if own.user_id != user_id:
            raise Fail(f"the row's own sign-in reached {own.user_id}, not {user_id}")
        return [d["device_id"] for d in own.devices() if d["device_id"] != own.device_id]
    return sessions


def synapse_sessions(server: sso.SynapseServer) -> Callable[[Dict[str, str], str], List[str]]:
    def sessions(account: Dict[str, str], user_id: str) -> List[str]:
        admin = server.register(f"admin{secrets.token_hex(3)}", admin=True)
        listed = admin.call("GET", f"/_synapse/admin/v2/users/{matrix.quote(user_id)}/devices").get("devices", [])
        return [d["device_id"] for d in listed]
    return sessions


def oauth_button(app: kit.App) -> str:
    node = next((n for n in app.tree() if n["role"] == "AXButton" and (kit.name_of(n) or "").startswith("Continue with ")), None)
    if node is None:
        raise Fail("the methods page of a server with the OAuth API draws no “Continue with <server>” button")
    return f"path={node['path']};role=AXButton"


def code_page(t: Row, app: kit.App, proxy: b20.TokenProxy, since: float) -> Dict[str, Any]:
    """The code page's parts once shown: the QR picture, the code and "Or enter the code at <address>", read against the
    device authorisation's answer the forwarder saw after `since`; returns that answer."""
    def answered() -> Optional[Dict[str, Any]]:
        found = [body_json(r.get("answer") or b"") for r in proxy.seen(after=since) if r.get("method") == "POST"]
        found = [a for a in found if a.get("user_code") and a.get("verification_uri")]
        return found[-1] if found else None

    grant = t.wait("the device authorisation's answer at the forwarder", answered, 30)
    address = grant["verification_uri"]
    steps.wait_shows_anywhere(t, app, grant["user_code"], 20)
    steps.wait_shows_anywhere(t, app, f"Or enter the code at {address}", 20)
    window = app.wait_for("the device sign-in window", 10, role="AXWindow")
    _, _, original_width, original_height = window["frame"]
    app.resize(560, 480)
    reveal = app.wait_for("the full-size QR code action", 20, role="AXButton", exact="Show QR Code")
    app.press(f"path={reveal['path']};role=AXButton")
    qr = t.wait("the code page's QR picture", lambda: next(
        (n for n in app.tree() if n["role"] == "AXImage" and any((n.get(key) or "").startswith(QR_LABEL) for key in ("description", "label", "title"))), None), 30)
    _, _, width, height = qr.get("frame") or [0, 0, 0, 0]
    t.check(width >= 200 and height >= 200 and abs(width - height) < 1, "the entire square QR code has room to render")
    app.wait_for("the active QR disclosure", 10, role="AXButton", exact="Hide QR Code")
    app.in_app_picture("device-sign-in-qr", "the disclosed device sign-in code", including_sheets=True)
    app.resize(int(original_width), int(original_height))
    t.note(f"the code page shows the QR picture “{qr.get('description')}”, the code and “Or enter the code at {address}”")
    if not grant.get("verification_uri_complete"):
        raise Fail("the device authorisation's answer names no address with the code in it to approve")
    return grant


def code_part(t: Row, server: sso.GoogleServer, proxy: b20.TokenProxy, google: sso.StandInGoogle) -> None:
    """The code sign-in: the poll that carries the tokens is lost; Try Again's new code names the same device."""
    tag = secrets.token_hex(3)
    lin = google.add_account(f"lin-{tag}", "Lin", "Coder")
    user_id = f"@lin-{tag}:localhost"
    part = Part(t, proxy, "code", "report-code.jsonl")
    app = sso.launch_with_loopback_browser(t, lin, part.report)
    try:
        sso.continue_to_methods(t, app, endpoint(proxy.url))
        button = t.wait(f"the methods page's “{ANOTHER_DEVICE}”",
                        lambda: kit.find_named(app.tree(), "AXButton", ANOTHER_DEVICE), 20)
        start = proxy.seen()[-1]["at"] if proxy.seen() else 0.0
        app.press(f"path={button['path']};role=AXButton")
        grant = code_page(t, app, proxy, start)
        # Armed before the approval: a pending poll is answered 400 and passes; the first poll answered 200 is lost.
        proxy.drop_next("POST", TOKEN)
        t.note(f"the other device's approval ended on: {approve_code(grant['verification_uri_complete'], lin)}")
        part.after_loss(app, FORBIDDEN + (CODE_EXPIRED,))
        retry_from = proxy.seen()[-1]["at"]
        part.again(app, f"path={button['path']};role=AXButton")
        grant = code_page(t, app, proxy, retry_from)
        t.note(f"the second approval ended on: {approve_code(grant['verification_uri_complete'], lin)}")
        line = sso.signed_in(t, part.report)
        part.seen.reported = line.get("deviceId")
        steps.skip_first_run(t, app)
        problems = part.finish(app, tuwunel_sessions(server)(lin, user_id))
        account_works(t, app, server, user_id, tag)
    finally:
        app.quit()
    if problems:
        raise Fail(" | ".join(problems))
    t.note(f"the code page said the end was unknown, Try Again's code named the same device {part.seen.reported}, and "
           f"tuwunel lists that one session")


@row("A20", "A sign-in whose last answer was lost says so, and signing in again leaves one session of this Mac",
     unlocked=True)
def a20(t: Row) -> None:
    google = sso.StandInGoogle(t.folder)
    t.cleanups.append(google.stop)
    base = t.instance.port_base
    parts = ro.Parts(t)

    sso_server = sso.GoogleServer(t.folder / "server-sso", base, google.issuer, oauth=False).start()
    t.servers.append(sso_server)
    sso_proxy = b20.TokenProxy(sso_server, base + 5, keep_host=True)
    t.cleanups.append(sso_proxy.close)
    parts.run("single sign-on on tuwunel", lambda: browser_part(
        t, "sso", sso_server, sso_proxy, google, lambda app: "role=AXButton;exact=Google", LOGIN,
        tuwunel_sessions(sso_server), "report-sso.jsonl"))

    t.new_root()
    oauth_url = f"http://127.0.0.1:{base + 6}"
    oauth_server = sso.GoogleServer(t.folder / "server-oauth", base + 1, google.issuer, oauth=True,
                                    client_url=oauth_url).start()
    t.servers.append(oauth_server)
    oauth_proxy = b20.TokenProxy(oauth_server, base + 6, keep_host=True)
    t.cleanups.append(oauth_proxy.close)
    parts.run("OAuth on tuwunel", lambda: browser_part(
        t, "oauth", oauth_server, oauth_proxy, google, oauth_button, TOKEN, tuwunel_sessions(oauth_server),
        "report-oauth.jsonl"))

    t.new_root()
    parts.run("code sign-in on tuwunel", lambda: code_part(t, oauth_server, oauth_proxy, google))

    t.new_root()

    def on_synapse() -> None:
        server = sso.SynapseServer(t.folder / "synapse", base + 2, google.issuer, password=True).start()
        t.servers.append(server)
        proxy = b20.TokenProxy(server, base + 7, keep_host=True)
        t.cleanups.append(proxy.close)
        browser_part(t, "sso", server, proxy, google, lambda app: "role=AXButton;exact=Google", LOGIN,
                     synapse_sessions(server), "report-synapse.jsonl")

    parts.run("single sign-on on Synapse", on_synapse)
    parts.end()
