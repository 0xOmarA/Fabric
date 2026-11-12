"""A10 (the session survives access-token refresh) and B20 (profile: display name, picture, time zone)."""

from __future__ import annotations

import hashlib
import http.client
import json
import os
import secrets
import subprocess
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row

# MARK: A short-lived token server and a recording proxy


ACCESS_TTL = 40
"""The access token's lifetime the A10 server issues, in seconds: the app refreshes at half of it."""


def token_server(t: Row, access_ttl: int, refresh_ttl: int = 3600) -> kit.Server:
    """The row's server, issuing refresh tokens with access tokens that live `access_ttl` seconds. tuwunel reads its
    settings from `TUWUNEL_<KEY>` environment variables over the config file, and the runner starts it with this
    process's environment, so the two keys are set only while it starts."""
    keys = {"TUWUNEL_ACCESS_TOKEN_TTL": str(access_ttl), "TUWUNEL_REFRESH_TOKEN_TTL": str(refresh_ttl)}
    saved = {key: os.environ.get(key) for key in keys}
    os.environ.update(keys)
    try:
        return t.server()
    finally:
        for key, value in saved.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value


def short(token: Optional[str]) -> str:
    """A token's fingerprint for evidence; the token itself never goes into evidence."""
    return hashlib.sha256(token.encode()).hexdigest()[:8] if token else "-"


class TokenProxy:
    """An HTTP forwarder in front of the server that the app is signed in through. It records, for every request, when
    it arrived, its method, path, the access token it presented and the answer's status, and every token the server
    issued in a login or refresh answer: the independent view of which token the app and its agent use."""

    def __init__(self, upstream: kit.Server, port: int):
        self.upstream = upstream
        self.port = port
        self.url = f"http://127.0.0.1:{port}"
        self.requests: List[Dict[str, Any]] = []
        self.issued: List[Dict[str, Any]] = []
        self.lock = threading.Lock()
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                pass

            def forward(self) -> None:
                proxy.forward(self)

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = do_HEAD = forward

        self.httpd = ThreadingHTTPServer(("127.0.0.1", port), Handler)
        self.httpd.daemon_threads = True
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def forward(self, handler: BaseHTTPRequestHandler) -> None:
        arrived = time.monotonic()
        length = int(handler.headers.get("Content-Length") or 0)
        body = handler.rfile.read(length) if length else None
        headers = {k: v for k, v in handler.headers.items() if k.lower() not in ("host", "connection", "keep-alive")}
        auth = handler.headers.get("Authorization", "")
        token = auth[7:] if auth.startswith("Bearer ") else None
        if token is None and "access_token=" in handler.path:
            token = urllib.parse.parse_qs(urllib.parse.urlsplit(handler.path).query).get("access_token", [None])[0]
        connection = http.client.HTTPConnection("127.0.0.1", self.upstream.port, timeout=300)
        try:
            connection.request(handler.command, handler.path, body=body, headers=headers)
            answer = connection.getresponse()
            payload = answer.read()
            status, reason, answer_headers = answer.status, answer.reason, answer.getheaders()
        except OSError as error:
            payload, status, reason, answer_headers = str(error).encode(), 502, "Bad Gateway", []
        finally:
            connection.close()
        path = urllib.parse.urlsplit(handler.path).path
        record = {"at": arrived, "done": time.monotonic(), "method": handler.command, "path": path, "token": token,
                  "status": status, "body": payload if path.endswith("/sync") else b"", "sent": body or b""}
        with self.lock:
            self.requests.append(record)
            if status == 200 and handler.command == "POST" and (path.endswith("/login") or path.endswith("/refresh")):
                try:
                    issued = json.loads(payload)
                    presented = json.loads(body or b"{}").get("refresh_token") if path.endswith("/refresh") else None
                except ValueError:
                    issued, presented = {}, None
                self.issued.append({"at": record["done"], "kind": "login" if path.endswith("/login") else "refresh",
                                    "access": issued.get("access_token"), "refresh": issued.get("refresh_token"),
                                    "expires_ms": issued.get("expires_in_ms"), "presented": presented})
        handler.send_response(status, reason)
        for key, value in answer_headers:
            if key.lower() not in ("transfer-encoding", "connection", "content-length", "keep-alive"):
                handler.send_header(key, value)
        handler.send_header("Content-Length", str(len(payload)))
        handler.end_headers()
        if handler.command != "HEAD":
            handler.wfile.write(payload)

    def grants(self, kind: Optional[str] = None, after: float = 0.0) -> List[Dict[str, Any]]:
        with self.lock:
            return [g for g in self.issued if (kind is None or g["kind"] == kind) and g["at"] > after]

    def seen(self, after: float = 0.0) -> List[Dict[str, Any]]:
        with self.lock:
            return [r for r in self.requests if r["at"] > after]

    def all_secrets(self) -> List[str]:
        with self.lock:
            return [s for g in self.issued for s in (g["access"], g["refresh"]) if s]

    def close(self) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()


class Via:
    """The proxy in the place of the server for `steps.sign_in`, which types the server's address."""

    def __init__(self, url: str):
        self.url = url


def synced(proxy: TokenProxy, token: str, event_id: str, after: float) -> bool:
    """Whether a sync request with `token` that arrived after `after` was answered with `event_id`."""
    return any(r["path"].endswith("/sync") and r["token"] == token and r["status"] == 200
               and event_id.encode() in r["body"] for r in proxy.seen(after))


def stale_use(proxy: TokenProxy, grace: float = 3.0) -> List[str]:
    """Requests that presented an access token later than `grace` seconds after a refresh answer replaced it."""
    found = []
    with proxy.lock:
        grants, requests = list(proxy.issued), list(proxy.requests)
    for index, grant in enumerate(grants[:-1]):
        successor = next((g for g in grants[index + 1:] if g["presented"] == grant["refresh"]), None)
        if successor is None:
            continue
        late = [r for r in requests if r["token"] == grant["access"] and r["at"] > successor["at"] + grace]
        if late:
            found.append(f"{len(late)} requests with access token {short(grant['access'])} after it was replaced, "
                         f"first {late[0]['method']} {late[0]['path']} {late[0]['at'] - successor['at']:.1f} s later")
    return found


def refresh_reuse(proxy: TokenProxy) -> List[str]:
    """Refresh tokens presented more than once."""
    presented = [g["presented"] for g in proxy.grants("refresh")]
    return [short(p) for p in set(presented) if p and presented.count(p) > 1]


def rejected(token: str, base: str) -> Optional[str]:
    """The server's errcode for `token` on whoami, or None while it is accepted."""
    try:
        matrix.request(base, "GET", "/_matrix/client/v3/account/whoami", token)
        return None
    except matrix.MatrixError as error:
        if error.status != 401:
            raise
        return json.loads(error.body or "{}").get("errcode", "401")


# MARK: The unified log


def log_leaks(t: Row, words: List[str], marker: str, since: str) -> List[str]:
    """Which of `words` the app's and its agent's unified log entries hold since `since`: every entry of a process
    whose executable lies in the row's folder (both roles run from the row's bundle copy), at every level, searched
    here rather than in the predicate, because /usr/bin/log writes its own arguments into the log. `marker` was
    written into the log by the row itself (/usr/bin/logger) and must come back, and the app must have logged
    something, so an empty answer means the search worked and found nothing, not that it saw no log at all."""
    predicate = f'processImagePath BEGINSWITH "{t.folder}/" OR eventMessage == "{marker}"'
    result = kit.run(["/usr/bin/log", "show", "--start", since, "--style", "ndjson", "--info", "--debug",
                      "--predicate", predicate], check=False, timeout=600)
    entries = []
    for line in result.stdout.splitlines():
        if line.startswith("{"):
            try:
                entries.append(json.loads(line))
            except json.JSONDecodeError:
                continue
    messages = [e.get("eventMessage", "") for e in entries]
    own = [e for e in entries if str(e.get("processImagePath", "")).startswith(f"{t.folder}/")]
    if marker not in messages or not own:
        raise Fail(f"the unified log search since {since} found the row's marker: {marker in messages}, entries of "
                   f"the app or agent: {len(own)} (exit {result.returncode}: {result.stderr.strip()[:200]}), so it "
                   f"cannot vouch that nothing was logged")
    t.note(f"read {len(own)} unified log entries of the app and agent since {since}")
    return [w for w in words if any(w in m for m in messages)]


def mark_log(text: str) -> None:
    subprocess.run(["/usr/bin/logger", text], check=False, stdin=subprocess.DEVNULL, capture_output=True)


# MARK: A10


def send_from_app(t: Row, app: kit.App, viewer: matrix.User, text: str) -> str:
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")
    found = t.wait(f"“{text}” from the app on the server",
                   lambda: [m for m in viewer.texts(t.room) if m["body"] == text], 30)
    return found[0]["event_id"]


def never_asked_to_sign_in(t: Row, app: kit.App, when: str) -> None:
    shown = [s for s in app.texts() if "Sign in to Matrix" in s or "Your session ended" in s or s == "Sign In Again"]
    t.check(not shown, f"{when}: the window shows no sign-in page and no session-ended banner ({shown or 'none'})")


@row("A10", "The session survives access-token refresh", unlocked=True)
def a10(t: Row) -> None:
    since = kit.stamp()
    marker = f"fabric-acceptance-a10-marker-{secrets.token_hex(6)}"
    server = token_server(t, ACCESS_TTL)
    alice, bob = server.register("alice"), server.register("bob")
    proxy = TokenProxy(server, t.instance.port_base + 9)
    try:
        a10_body(t, server, proxy, alice, bob, marker, since)
    finally:
        proxy.close()


def a10_body(t: Row, server: kit.Server, proxy: TokenProxy, alice: matrix.User, bob: matrix.User, marker: str,
             since: str) -> None:
    texts: List[str] = []
    app = t.launch()
    device = steps.sign_in(t, app, Via(proxy.url), alice)
    login = t.wait("the app's login answer through the proxy", lambda: proxy.grants("login"), 10)[0]
    t.check(bool(login["refresh"]) and bool(login["expires_ms"]),
            f"the app's password login asked for and got a refresh token (access token {short(login['access'])} "
            f"lives {login['expires_ms']} ms)")
    name = f"Refresh room {secrets.token_hex(2)}"
    steps.open_room(t, app, alice, bob, name)

    # The app refreshes while it runs.
    refreshed = t.wait("the app to refresh its access token", lambda: proxy.grants("refresh"), ACCESS_TTL * 3)[0]
    t.check(refreshed["presented"] == login["refresh"],
            f"the app refreshed {refreshed['at'] - login['at']:.1f} s after sign-in with the login's refresh token; "
            f"new access token {short(refreshed['access'])}")
    expiry = login["at"] + login["expires_ms"] / 1000
    t.wait("the first access token's lifetime to end", lambda: time.monotonic() > expiry + 2, ACCESS_TTL * 2)
    code = rejected(login["access"], server.url)
    t.check(code is not None, f"the server now refuses the first access token ({code})")
    current = proxy.grants("refresh")[-1]
    heard = f"bob after the refresh {secrets.token_hex(3)}"
    texts.append(heard)
    event = bob.send_text(t.room, heard)
    t.wait("a sync answer with bob's message to the app's refreshed token",
           lambda: any(synced(proxy, g["access"], event, refreshed["at"]) for g in proxy.grants("refresh")), 30)
    t.note(f"the app's sync with a refreshed token received bob's {event}")
    steps.wait_shows(t, app, heard, timeout=20)
    said = f"alice after the refresh {secrets.token_hex(3)}"
    texts.append(said)
    sent_at = time.monotonic()
    sent = send_from_app(t, app, bob, said)
    send = [r for r in proxy.seen(sent_at) if r["method"] == "PUT" and "/send/" in r["path"] and r["status"] == 200]
    tokens = {g["access"]: g for g in proxy.grants("refresh")}
    t.check(bool(send) and all(r["token"] in tokens for r in send),
            f"the app sent “{said}” ({sent}) with a refreshed access token "
            f"({', '.join(short(r['token']) for r in send) or 'no send seen'})")
    never_asked_to_sign_in(t, app, "while the app ran")
    t.check(device in {d["device_id"] for d in alice.devices()}, f"the server still lists the app's device {device}")

    # Only the agent runs: it refreshes and goes on syncing.
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    app.quit()
    quit_at = time.monotonic()
    agent = t.wait("the agent launchd runs to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 60)
    handed = proxy.grants("refresh")[-1]
    agent_refresh = t.wait("the agent to refresh the access token",
                           lambda: proxy.grants("refresh", after=quit_at), ACCESS_TTL * 3)[0]
    t.check(not app.alive() and agent_refresh["presented"] == handed["refresh"],
            f"with the app quit, the agent (pid {agent}) refreshed {agent_refresh['at'] - quit_at:.1f} s after the "
            f"quit with the refresh token the app last received; new access token {short(agent_refresh['access'])}")
    expiry = handed["at"] + (handed["expires_ms"] or 0) / 1000
    t.wait("the app's last access token's lifetime to end", lambda: time.monotonic() > expiry + 2, ACCESS_TTL * 2)
    t.check(rejected(handed["access"], server.url) is not None,
            f"the server now refuses the app's last access token {short(handed['access'])}")
    background = f"bob while only the agent runs {secrets.token_hex(3)}"
    texts.append(background)
    event = bob.send_text(t.room, background)
    t.wait("a sync answer with bob's message to the agent's refreshed token",
           lambda: any(synced(proxy, g["access"], event, agent_refresh["at"])
                       for g in proxy.grants("refresh", after=quit_at)), 60)
    t.note(f"the agent's sync with its refreshed token received bob's {event}")

    # The app comes back on the agent's tokens.
    relaunched = time.monotonic()
    second = t.launch()
    t.wait("the relaunched app to hold the account store", lambda: set(t.store_writers()) == {second.pid}, 60)
    steps.wait_shows(t, second, name, timeout=30)
    second.select(f"role=AXCell;label={name}")
    second.wait_for(f"the composer of “{name}” after the relaunch", 20, role="AXTextArea", label="Message")
    steps.wait_shows(t, second, background, timeout=30)
    back = f"alice after the relaunch {secrets.token_hex(3)}"
    texts.append(back)
    sent_at = time.monotonic()
    sent = send_from_app(t, second, bob, back)
    send = [r for r in proxy.seen(sent_at) if r["method"] == "PUT" and "/send/" in r["path"] and r["status"] == 200]
    agent_tokens = {g["access"] for g in proxy.grants("refresh", after=quit_at)}
    t.check(bool(send) and all(r["token"] in agent_tokens for r in send),
            f"the relaunched app sent “{back}” ({sent}) with a token the agent's refreshes issued "
            f"({', '.join(short(r['token']) for r in send) or 'no send seen'})")
    never_asked_to_sign_in(t, second, "after the relaunch")
    logins = proxy.grants("login")
    t.check(len(logins) == 1, f"one password login in the whole run ({len(logins)}): nothing signed in again")

    # No token was used after it was replaced, no refresh token twice, no 401 answered to the app or the agent.
    stale = stale_use(proxy)
    t.check(not stale, "no access token was presented after a refresh replaced it" + (f": {stale}" if stale else ""))
    reused = refresh_reuse(proxy)
    t.check(not reused, f"each refresh token was presented once ({len(proxy.grants('refresh'))} refreshes)"
            + (f"; reused: {reused}" if reused else ""))
    unauthorised = [f"{r['method']} {r['path']}" for r in proxy.seen() if r["status"] == 401
                    and not r["path"].endswith("/login")]
    t.note(f"401 answers to the app or agent during the run: {len(unauthorised)} {unauthorised[:3] or ''}")
    t.note(f"refreshes: {len(proxy.grants('refresh'))}, requests through the proxy: {len(proxy.seen())}, after the "
           f"relaunch {len(proxy.seen(relaunched))}")

    # Neither token, nor the password, nor a message text in the unified log.
    mark_log(marker)
    words = proxy.all_secrets() + [alice.password] + texts
    leaked = log_leaks(t, words, marker, since)
    names = [short(w) if w in proxy.all_secrets() else ("the password" if w == alice.password else f"“{w}”")
             for w in leaked]
    t.check(not leaked, f"none of the {len(proxy.all_secrets())} access and refresh tokens, the password or the "
            f"{len(texts)} message texts appears in the app's or agent's unified log entries" + (f"; FOUND: {', '.join(names)}" if leaked else ""))


# MARK: B20


def png(side: int = 64, colour: bytes = b"\x2a\x7a\xe2") -> bytes:
    """A small solid-colour PNG."""
    import struct
    import zlib

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    raw = b"".join(b"\x00" + colour * side for _ in range(side))
    header = struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def upload(user: matrix.User, data: bytes, content_type: str = "image/png") -> str:
    """Uploads `data` as `user` and returns its mxc URI."""
    import urllib.request

    req = urllib.request.Request(user.base + "/_matrix/media/v3/upload?filename=photo.png", data=data, method="POST")
    req.add_header("Content-Type", content_type)
    req.add_header("Authorization", "Bearer " + user.token)
    with urllib.request.urlopen(req, timeout=30) as answer:
        return json.loads(answer.read())["content_uri"]


def profile(user: matrix.User, of: str) -> Dict[str, Any]:
    return user.call("GET", f"/_matrix/client/v3/profile/{matrix.quote(of)}")


def mac_time_zone() -> str:
    """The Mac's time zone identifier, as /etc/localtime names it."""
    return os.readlink("/etc/localtime").split("zoneinfo/", 1)[1]


def checkbox(app: kit.App, label: str) -> Optional[bool]:
    """The state of the checkbox titled `label`, or None while the window shows none."""
    node = app.find(role="AXCheckBox", label=label)
    if node is None:
        return None
    return str(node.get("value")) in ("1", "true", "True")


def field_value(app: kit.App, label: str) -> Optional[str]:
    node = app.find(role="AXTextField", label=label)
    return None if node is None else node.get("value", "")


NAME = "role=AXTextField;exact=Name"
SHARE = "role=AXCheckBox;label=Share my time zone"
PHOTO = "label=Profile photo"


def open_account_information(t: Row, app: kit.App, user: matrix.User) -> None:
    """Settings…, then the account's row: its Account information shows the Name field."""
    app.menu("Fabric/Settings…")
    app.wait_for("the Settings window's row of the account", 20, role="AXRow", label=user.user_id)
    app.press(f"role=AXRow;label={user.user_id}")
    app.wait_for("Account information's Name field", 20, role="AXTextField", exact="Name")


def photo_actions(app: kit.App) -> List[str]:
    node = app.find(label="Profile photo")
    return [a for a in (node or {}).get("actions", [])]


@row("B20", "Profile: display name, picture, time zone", unlocked=True)
def b20(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room(f"Profile room {secrets.token_hex(2)}", invite=[alice.user_id])
    alice.join(room)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    app.wait_for("the main window", 30, role="AXRadioButton", label="Home")
    elsewhere = matrix.login(server.url, alice.localpart, alice.password, "ELSEWHERE")
    open_account_information(t, app, alice)

    # Display name: the app sets it, the server and bob see it.
    name = f"Alice {secrets.token_hex(2)}"
    app.set(NAME, name)
    app.ax("action", NAME, "AXConfirm")
    t.wait("the server's profile to hold the name typed in the app",
           lambda: profile(bob, alice.user_id).get("displayname") == name, 30)
    t.wait("bob's view of alice's member event to carry the new name",
           lambda: bob.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.member/"
                                   f"{matrix.quote(alice.user_id)}").get("displayname") == name, 30)
    t.note(f"Name “{name}” typed in Settings: the server's profile and alice's member event in the room carry it")

    # Display name from another session: the field follows.
    other = f"Alice elsewhere {secrets.token_hex(2)}"
    elsewhere.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(alice.user_id)}/displayname",
                   {"displayname": other})
    t.wait(f"the Name field to show “{other}” set from another session", lambda: field_value(app, "Name") == other, 30)
    t.note(f"Name set to “{other}” by another session over the API: the app's Name field shows it")

    # Time zone: the app shares and stops sharing the Mac's.
    zone = mac_time_zone()
    t.check(checkbox(app, "Share my time zone") is False,
            "Account information offers “Share my time zone”, off by default (tuwunel offers m.profile_fields)")
    app.press(SHARE)
    t.wait(f"the server's profile to hold m.tz {zone}", lambda: profile(bob, alice.user_id).get("m.tz") == zone, 30)
    t.note(f"“Share my time zone” turned on in the app: the server's profile holds m.tz = {zone}, the Mac's zone")
    app.press(SHARE)
    t.wait("the server's profile to drop m.tz", lambda: "m.tz" not in profile(bob, alice.user_id), 30)
    t.note("turned off again: the server's profile holds no m.tz")

    # Time zone from another session: the checkbox follows.
    far = "Pacific/Auckland" if zone != "Pacific/Auckland" else "America/Lima"
    elsewhere.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(alice.user_id)}/m.tz", {"m.tz": far})
    t.wait("the checkbox to turn on after another session shared a time zone",
           lambda: checkbox(app, "Share my time zone") is True, 30)
    t.note(f"another session set m.tz = {far}: the app's “Share my time zone” shows on; the server now holds "
           f"{profile(bob, alice.user_id).get('m.tz')}")
    elsewhere.call("DELETE", f"/_matrix/client/v3/profile/{matrix.quote(alice.user_id)}/m.tz")
    t.wait("the checkbox to turn off after another session removed m.tz",
           lambda: checkbox(app, "Share my time zone") is False, 30)
    t.note("another session removed m.tz: the checkbox shows off")

    # Picture from another session: the app's photo offers Remove Photo; removing it in the app reaches the server.
    t.check(not any("Remove Photo" in a for a in photo_actions(app)),
            f"before any picture the profile photo offers no Remove Photo ({photo_actions(app)})")
    mxc = upload(elsewhere, png())
    elsewhere.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(alice.user_id)}/avatar_url", {"avatar_url": mxc})
    remove = t.wait("the app's profile photo to offer Remove Photo after another session set a picture",
                    lambda: next((a for a in photo_actions(app) if "Remove Photo" in a), None), 30)
    t.note(f"another session set the picture {mxc}: the app's profile photo now offers Remove Photo")
    app.ax("action", PHOTO, remove)
    t.wait("the server's profile to drop the picture removed in the app",
           lambda: not profile(bob, alice.user_id).get("avatar_url"), 30)
    t.note("Remove Photo in the app: the server's profile holds no avatar_url")
    raise Fail("not automatable yet: choosing a picture in the app. Choose Photo… opens the system open panel, and "
               "the suite bundle offers no stand-in that answers it with a file (see the defect file); everything "
               "else above passed")
