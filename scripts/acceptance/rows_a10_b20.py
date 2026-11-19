"""A10 (the session survives access-token refresh) and B20 (profile: display name, picture, time zone)."""

from __future__ import annotations

import hashlib
import http.client
import json
import os
import secrets
import threading
import time
import urllib.parse
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional, Tuple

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


DATE_MODES = ("doubled", "single", "none")
"""How the A10 proxy hands on the server's `Date`: after its own, as Python's http.server does (so the app receives two
dates joined in one value), alone, or not at all. A10 runs one round in each, in this order, in one session."""

DATE_WORDS = {"doubled": "after the proxy’s own", "single": "alone", "none": "removed"}
"""How a round's notes name its `Date`."""


class TokenProxy:
    """An HTTP forwarder in front of the server that the app is signed in through. It records, for every request, when
    it arrived, its method, path, the access token it presented and the answer's status, and every token the server
    issued in a login or refresh answer: the independent view of which token the app and its agent use. `dates` is one
    of `DATE_MODES`.

    `drop_next(method, path)` arms one lost answer: the next such request the server answers with a success is forwarded,
    the answer read, and the connection closed without a byte written back (the server did the work; the app never hears
    it). Its record says `dropped`. With `keep_host` the request reaches the server under the forwarder's own address
    (the `Host` the app sent), so a server that builds addresses from it (an OAuth server's endpoints) builds the
    forwarder's. Each record keeps the whole request target (`target`, with its query) and, for a request outside the
    client API (an OAuth server's, such as a device authorisation), the answer's body (`answer`), in memory only."""

    def __init__(self, upstream: kit.Server, port: int, dates: str = "doubled", keep_host: bool = False):
        if dates not in DATE_MODES:
            raise kit.SetupError(f"dates must be one of {', '.join(DATE_MODES)}, not {dates!r}")
        self.dates = dates
        self.keep_host = keep_host
        self.drops: List[Tuple[str, str]] = []
        self.upstream = upstream
        self.port = port
        self.url = f"http://127.0.0.1:{port}"
        self.requests: List[Dict[str, Any]] = []
        self.issued: List[Dict[str, Any]] = []
        # Requests forwarded and not yet answered, by a number of their own: what a process still waits on.
        self.open: Dict[int, Dict[str, Any]] = {}
        self.opened = 0
        self.lock = threading.Lock()
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                pass

            def forward(self) -> None:
                proxy.forward(self)

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = do_HEAD = forward

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                pass  # a client that closed its connection (a cancelled long-poll); every answer is recorded above

        self.httpd = Quiet(("127.0.0.1", port), Handler)
        self.httpd.daemon_threads = True
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def forward(self, handler: BaseHTTPRequestHandler) -> None:
        arrived = time.monotonic()
        length = int(handler.headers.get("Content-Length") or 0)
        body = handler.rfile.read(length) if length else None
        dropped_headers = ("connection", "keep-alive") if self.keep_host else ("host", "connection", "keep-alive")
        headers = {k: v for k, v in handler.headers.items() if k.lower() not in dropped_headers}
        auth = handler.headers.get("Authorization", "")
        token = auth[7:] if auth.startswith("Bearer ") else None
        if token is None and "access_token=" in handler.path:
            token = urllib.parse.parse_qs(urllib.parse.urlsplit(handler.path).query).get("access_token", [None])[0]
        with self.lock:
            self.opened += 1
            ticket = self.opened
            self.open[ticket] = {"at": arrived, "method": handler.command, "path": urllib.parse.urlsplit(handler.path).path,
                                 "target": handler.path, "token": token}
        connection = http.client.HTTPConnection("127.0.0.1", self.upstream.port, timeout=300)
        try:
            # A `Host` among the headers replaces the one http.client would write (the upstream's).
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
                  "status": status, "body": payload if path.endswith("/sync") else b"", "sent": body or b"",
                  "errcode": errcode(payload) if status >= 400 else None, "target": handler.path,
                  "answer": payload if not path.startswith("/_matrix/") else b"", "dropped": False}
        with self.lock:
            armed = next((d for d in self.drops if d == (handler.command, path)), None) if 200 <= status < 300 else None
            if armed is not None:
                self.drops.remove(armed)
                record["dropped"] = True
            self.requests.append(record)
            self.open.pop(ticket, None)
            if status == 200 and handler.command == "POST" and (path.endswith("/login") or path.endswith("/refresh")):
                try:
                    issued = json.loads(payload)
                    presented = json.loads(body or b"{}").get("refresh_token") if path.endswith("/refresh") else None
                except ValueError:
                    issued, presented = {}, None
                self.issued.append({"at": record["done"], "kind": "login" if path.endswith("/login") else "refresh",
                                    "access": issued.get("access_token"), "refresh": issued.get("refresh_token"),
                                    "expires_ms": issued.get("expires_in_ms"), "presented": presented,
                                    "dates": self.dates})
        if record["dropped"]:
            # The server answered; the app never hears it.
            handler.close_connection = True
            return
        try:
            if self.dates == "doubled":
                handler.send_response(status, reason)  # http.server stamps its own Server and Date first
            else:
                handler.send_response_only(status, reason)
            for key, value in answer_headers:
                if key.lower() in ("transfer-encoding", "connection", "content-length", "keep-alive"):
                    continue
                if key.lower() == "date" and self.dates == "none":
                    continue
                handler.send_header(key, value)
            handler.send_header("Content-Length", str(len(payload)))
            handler.end_headers()
            if handler.command != "HEAD":
                handler.wfile.write(payload)
        except (BrokenPipeError, ConnectionResetError):
            # The client gave up on the request (a long-poll it cancelled); the record above still holds.
            handler.close_connection = True

    def drop_next(self, method: str, path: str) -> None:
        """Arms one lost answer: the next `method` request to `path` (no query) that the server answers with a success."""
        with self.lock:
            self.drops.append((method, path))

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


def errcode(payload: bytes) -> Optional[str]:
    try:
        return json.loads(payload or b"{}").get("errcode")
    except (ValueError, AttributeError):
        return None


def refresh_timing(proxy: TokenProxy) -> List[Dict[str, Any]]:
    """For each refresh: how long after the replaced token was issued it came, that token's lifetime, and how many
    requests carrying the replaced token the server answered M_UNKNOWN_TOKEN before it."""
    with proxy.lock:
        grants, requests = list(proxy.issued), list(proxy.requests)
    found = []
    for grant in grants:
        if grant["kind"] != "refresh":
            continue
        replaced = next((g for g in grants if g["refresh"] == grant["presented"]), None)
        if replaced is None:
            continue
        refused = [r for r in requests if r["token"] == replaced["access"] and r["errcode"] == "M_UNKNOWN_TOKEN"]
        found.append({"after": grant["at"] - replaced["at"], "lifetime": (replaced["expires_ms"] or 0) / 1000,
                      "refused": len(refused), "first_refused": refused[0]["path"] if refused else None,
                      "token": short(replaced["access"])})
    return found


HALF_LIFE_BAND = (0.45, 0.6)
"""Where a token's first refresh must fall, as a fraction of its lifetime: the design refreshes at half the lifetime, at
the first quiet moment after it."""

TAKEOVER_PATIENCE = 15.0
"""How soon, in seconds, a new owner that never saw when its token arrived (no readable `Date`) must refresh it after
taking the account over: counted from its first sync answer after the take-over, the first moment the row can see that
it holds the store and its first sync segment can commit."""

UNREADABLE_DATES = ("none", "doubled")
"""The proxy's `Date` modes that leave the app no server clock to read: none at all, or two dates joined in one value,
which the app reads as none (token-refresh-2)."""


def refresh_schedule(proxy: TokenProxy, takeovers: List[float]) -> List[str]:
    """The refreshes that broke the schedule: each token's refresh must come between `HALF_LIFE_BAND` of its lifetime.
    A token whose answer had no readable `Date` (`UNREADABLE_DATES`) is scheduled on the receiving process's estimate of
    the server's clock when that process read a `Date` earlier, and otherwise counted from the answer's arrival in that
    process; an owner that took the account over (at one of `takeovers`) after the token was issued and can read no
    server clock never saw it arrive, so it refreshes such a token once within `TAKEOVER_PATIENCE` of its first sync
    answer after taking over. Either way it comes before the token expires."""
    with proxy.lock:
        grants = list(proxy.issued)
    broken = []
    for grant in grants:
        if grant["kind"] != "refresh":
            continue
        replaced = next((g for g in grants if g["refresh"] == grant["presented"]), None)
        if replaced is None or not replaced["expires_ms"]:
            continue
        lifetime = replaced["expires_ms"] / 1000
        age = grant["at"] - replaced["at"]
        taken = [at for at in takeovers if replaced["at"] < at <= grant["at"]]
        in_band = HALF_LIFE_BAND[0] <= age / lifetime <= HALF_LIFE_BAND[1]
        if replaced["dates"] in UNREADABLE_DATES and taken:
            started = first_sync_answer(proxy, taken[-1]) or taken[-1]
            if (grant["at"] - started > TAKEOVER_PATIENCE and not in_band) or age >= lifetime:
                broken.append(f"token {short(replaced['access'])} ({replaced['dates']} Date) refreshed "
                              f"{grant['at'] - started:.1f} s after its new owner's first sync answer, {age:.1f} s of "
                              f"{lifetime:.0f}{takeover_timing(proxy, taken, grant['at'])}")
        elif not in_band:
            broken.append(f"token {short(replaced['access'])} ({replaced['dates']} Date) refreshed {age:.1f} s of "
                          f"{lifetime:.0f} after issue{takeover_timing(proxy, taken, grant['at'])}")
    return broken


def first_sync_answer(proxy: TokenProxy, since: float) -> Optional[float]:
    """When the first sync request that arrived after `since` was answered 200, or None when none was."""
    return next((r["done"] for r in proxy.seen(since) if r["path"].endswith("/sync") and r["status"] == 200), None)


def takeover_timing(proxy: TokenProxy, taken: List[float], refreshed: float) -> str:
    """For a refresh that broke the schedule after another process took the account over (`taken`, the take-overs
    between the token's issue and its refresh): when, after the last of them, the new owner's first sync answer came
    and when the refresh came, so a failure says whether the new owner was late to start or late to refresh."""
    if not taken:
        return ""
    since = taken[-1]
    synced_at = first_sync_answer(proxy, since)
    first = f"{synced_at - since:.1f} s" if synced_at is not None else "never"
    return f"; the new owner took over before it: first sync answer {first} after the take-over, refresh {refreshed - since:.1f} s after it"


def first_token_after(proxy: TokenProxy, after: float) -> Optional[str]:
    """The access token of the first request that carried one and arrived after `after`."""
    return next((r["token"] for r in proxy.seen(after) if r["token"]), None)


def agent_gone(t: Any, pid: int) -> Optional[str]:
    """Words for an agent that no longer serves the account, None while it does: its job no longer loaded, or the job
    running another process than `pid`, or none (2026-11-17 21:25: another folder's tests booted the real job out in the
    middle of the row, and the row read only "no finished request")."""
    state = t.agent()
    if state is None:
        return f"THE AGENT IS GONE: its job is no longer loaded (it ran as pid {pid})"
    running = state.get("pid", "")
    if not running.isdigit():
        return f"THE AGENT IS GONE: its job is loaded but runs no process (it ran as pid {pid})"
    if int(running) != pid:
        return f"THE AGENT WAS REPLACED: its job now runs pid {running}, not pid {pid}"
    return None


def agent_log(t: Row, pid: int, since: datetime) -> List[str]:
    """The last 30 lines process `pid` logged since `since` (its category and message), for a failed wait: ownership,
    sync and refresh say there whether the agent's runtime ended, yielded or waits."""
    return [f"{e.get('category', '')}: {e['eventMessage']}" for e in t.log(f"processID == {pid}", since=since)][-30:]


def first_request_after(proxy: TokenProxy, after: float) -> Optional[Dict[str, Any]]:
    """The first request that carried an access token and arrived after `after`."""
    return next((r for r in proxy.seen(after) if r["token"]), None)


def newest_grant_before(proxy: TokenProxy, moment: float) -> Optional[Dict[str, Any]]:
    """The newest login or refresh the server had answered at `moment`."""
    return next((g for g in reversed(proxy.grants()) if g["at"] <= moment), None)


def told_grant(proxy: TokenProxy, grant: Optional[Dict[str, Any]], since: float) -> str:
    """A grant in words: its access token, how and when it was issued relative to `since`, and from which token."""
    if grant is None:
        return "a token the proxy never saw issued"
    when = f"{grant['at'] - since:+.1f} s"
    if grant["kind"] != "refresh":
        return f"{short(grant['access'])} (the login at {when})"
    parent = next((g for g in proxy.grants() if g["refresh"] and g["refresh"] == grant["presented"]), None)
    return (f"{short(grant['access'])} (a refresh at {when} with the refresh token of "
            f"{short(parent['access']) if parent else 'a grant the proxy never saw'})")


def token_standing(proxy: TokenProxy, request: Dict[str, Any], since: float) -> Tuple[str, str]:
    """Whether `request` carried the newest access token the server had issued when the request arrived ("newest"),
    an older one ("stale": a token used after a newer one existed), or one the proxy never saw issued ("unknown"); and
    the words for it, both grants told, times relative to `since`. The record is read as it stood at the request, so a
    refresh between the check's last look and the request is never taken for a stale token."""
    newest = newest_grant_before(proxy, request["at"])
    own = next((g for g in proxy.grants() if g["access"] == request["token"]), None)
    words = f"{told_grant(proxy, own, since)}; the newest the server had issued then: {told_grant(proxy, newest, since)}"
    if own is None or newest is None:
        return "unknown", words
    return ("newest" if own is newest else "stale"), words


class Via:
    """The proxy in the place of the server for `steps.sign_in`, which types the server's address."""

    def __init__(self, url: str):
        self.url = url


def synced_any(proxy: TokenProxy, event_id: str, after: float) -> bool:
    """Whether a sync request that arrived after `after`, with any token, was answered with `event_id`."""
    return any(r["path"].endswith("/sync") and r["status"] == 200 and event_id.encode() in r["body"] for r in proxy.seen(after))


def synced_on_refreshed(proxy: TokenProxy, after: float) -> bool:
    """Whether a sync request that arrived after `after` was answered 200 on a token refreshed after `after`."""
    tokens = {g["access"] for g in proxy.grants("refresh", after=after)}
    return any(r["path"].endswith("/sync") and r["status"] == 200 and r["token"] in tokens for r in proxy.seen(after))


def synced(proxy: TokenProxy, token: str, event_id: str, after: float) -> bool:
    """Whether a sync request with `token` that arrived after `after` was answered with `event_id`."""
    return any(r["path"].endswith("/sync") and r["token"] == token and r["status"] == 200
               and event_id.encode() in r["body"] for r in proxy.seen(after))


def message_reached(records: List[Dict[str, Any]], event_id: str, refreshed: List[str], replaced: str,
                    refreshed_at: float, grace: float = 3.0) -> Optional[Dict[str, Any]]:
    """The sync answer that brought `event_id` to the app across a refresh: one on a refreshed token that began after
    the refresh, or the long poll the app began on the `replaced` token before the refresh (within `grace`), which the
    server answers at its end. On 2026-11-19 a relaunch late in the agent's token's life (10.9 and 12.4 s, then 11.5 and
    12.1 s with the relaunch held) put the app's 30 s poll across the refresh, and bob's message came in it 0.2 s after
    he sent it; the next poll used the refreshed token. A request begun on the replaced token after the refresh is
    judged by `stale_use`, never here."""
    syncs = [r for r in records if r["path"].endswith("/sync") and r["status"] == 200 and event_id.encode() in r["body"]]
    late = next((r for r in syncs if r["token"] in refreshed and r["at"] > refreshed_at), None)
    if late is not None:
        return late
    return next((r for r in syncs if r["token"] == replaced and r["at"] <= refreshed_at + grace), None)


def open_requests(proxy: TokenProxy, since: float) -> List[str]:
    """The requests that arrived after `since` and are not answered yet: start, method, path and token."""
    with proxy.lock:
        waiting = sorted(proxy.open.values(), key=lambda r: r["at"])
    return [f"+{r['at'] - since:.1f} s {r['method']} {r['path']} {short(r['token'] or '')}" for r in waiting if r["at"] > since]


def since_of(target: str) -> Optional[str]:
    """The `since` a sync request target names, if any."""
    return urllib.parse.parse_qs(urllib.parse.urlsplit(target).query).get("since", [None])[0]


def next_batch_of(body: bytes) -> Optional[str]:
    """The `next_batch` of a sync answer's body, if it reads."""
    try:
        return json.loads(body).get("next_batch")
    except (ValueError, AttributeError):
        return None


def sync_story(proxy: TokenProxy, since: float, event_id: str) -> str:
    """What the agent's last answered sync after `since` returned (its `next_batch`, whether it held `event_id`) against
    the next sync it asked for: answered, still open (with its `since`), or none at all."""
    syncs = [r for r in proxy.seen(since) if r["path"].endswith("/sync")]
    answered = [r for r in syncs if r["status"] == 200]
    if not answered:
        return "no sync of the agent was answered 200 after the quit"
    last = max(answered, key=lambda r: r["done"])
    told = (f"the last answered sync (+{last['at'] - since:.1f}..{last['done'] - since:.1f} s, {short(last['token'] or '')}) "
            f"returned next_batch {next_batch_of(last['body'])} and {'held' if event_id.encode() in last['body'] else 'did not hold'} "
            f"the message")
    later = [r for r in syncs if r["at"] >= last["done"]]
    with proxy.lock:
        waiting = [r for r in proxy.open.values() if r["path"].endswith("/sync") and r["at"] >= last["done"]]
    if later:
        nxt = min(later, key=lambda r: r["at"])
        return f"{told}; the next sync arrived at +{nxt['at'] - since:.1f} s with since {since_of(nxt['target'])}"
    if waiting:
        nxt = min(waiting, key=lambda r: r["at"])
        return f"{told}; the next sync is still open since +{nxt['at'] - since:.1f} s with since {since_of(nxt['target'])}"
    return f"{told}; THE AGENT ASKED FOR NO SYNC AFTER IT"


def exchanges_since(proxy: TokenProxy, since: float, event_id: str) -> str:
    """What the agent exchanged since `since`, for a failed wait: the refreshes and their tokens, then the last 25
    requests (seconds after `since`, method, path, status, token, error code, and whether a sync answer held
    `event_id`), so a failure says whether the agent stopped syncing, synced with another token, or was refused."""
    grants = [f"+{g['at'] - since:.1f} s {short(g['presented'] or '')}→{short(g['access'])}" for g in proxy.grants("refresh", after=since)]
    lines = []
    for r in proxy.seen(since)[-25:]:
        held = " holds the message" if r["path"].endswith("/sync") and event_id.encode() in r["body"] else ""
        lines.append(f"+{r['at'] - since:.1f}..{r['done'] - since:.1f} s {r['method']} {r['path']} {r['status']} "
                     f"{short(r['token'] or '')}{' ' + r['errcode'] if r['errcode'] else ''}{held}")
    return f"refreshes since the quit: {grants or 'none'}; the agent's last requests: {lines or 'none'}"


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


def log_leaks(t: Row, pids: List[int], words: List[str]) -> List[str]:
    """Which of `words` the unified log entries of `pids` (the app's launches and the agent) hold since the row began,
    at every level, searched here rather than in the predicate, because /usr/bin/log writes its own arguments into the
    log. The entries are chosen by process id, not by path: every row's bundle is a clone of the same binary, and the
    log names all of them by the path of whichever copy it saw first. The read is `kit.LeakScan`'s (`t.leak_scan`,
    made before the first launch): it counts only when the debug marker each app wrote comes back in clear, so an
    empty answer means the search worked and found nothing, not that it saw no log at all."""
    entries = t.leak_scan.checked_entries(pids)
    messages = [e.get("eventMessage", "") for e in entries]
    fabric = sum(1 for e in entries if str(e.get("subsystem", "")).startswith("app.fabric"))
    t.note(f"read {len(entries)} unified log entries of pids {sorted(set(pids))} since the row began, {fabric} of them "
           f"under Fabric's own subsystem")
    return [w for w in words if any(w in m for m in messages)]


def act(app: kit.App, *arguments: str, patience: float = 30) -> None:
    """One driver command on the app, asked again while the driver answers "no windows" (exit 2): a busy app on a
    loaded Mac does not answer Accessibility within the driver's 5 s, which is not an answer about its windows. Any
    other failure, or "no windows" for `patience` seconds, fails the row."""
    deadline = time.monotonic() + patience
    while True:
        result = app.ax(*arguments, check=False)
        if result.returncode == 0:
            return
        if result.returncode != 2 or time.monotonic() > deadline:
            raise Fail(f"axdrive {' '.join(arguments)}: {result.stderr.strip()}")
        time.sleep(1)


# MARK: A10


def send_from_app(t: Row, app: kit.App, viewer: matrix.User, text: str) -> str:
    act(app, "set", "role=AXTextArea;label=Message", text)
    act(app, "press", "role=AXButton;exact=Send")
    found = t.wait(f"“{text}” from the app on the server",
                   lambda: [m for m in viewer.texts(t.room) if m["body"] == text], 30)
    return found[0]["event_id"]


def never_asked_to_sign_in(t: Row, app: kit.App, when: str) -> None:
    ended = ("Sign in to Matrix", "Your session ended", "The server stopped renewing this session")
    shown = [s for s in app.texts() if any(sentence in s for sentence in ended) or s == "Sign In Again"]
    t.check(not shown, f"{when}: the window shows no sign-in page and no session-ended banner ({shown or 'none'})")


@row("A10", "The session survives access-token refresh", unlocked=True)
def a10(t: Row) -> None:
    server = token_server(t, ACCESS_TTL)
    alice, bob = server.register("alice"), server.register("bob")
    proxy = TokenProxy(server, t.instance.port_base + 9)
    try:
        a10_body(t, server, proxy, alice, bob)
    finally:
        proxy.close()


def a10_body(t: Row, server: kit.Server, proxy: TokenProxy, alice: matrix.User, bob: matrix.User) -> None:
    """One session through three rounds, one for each way the proxy hands on the server's `Date` (`DATE_MODES`): in
    each the app refreshes, quits, the agent refreshes alone, and the app comes back on the agent's token. Each token is
    judged by the `Date` of the answer that issued it."""
    texts: List[str] = []
    agents: List[int] = []
    takeovers: List[float] = []
    t.leak_scan = kit.LeakScan(t)
    app = t.launch()
    device = steps.sign_in(t, app, Via(proxy.url), alice)
    t.leak_scan.mark()
    login = t.wait("the app's login answer through the proxy", lambda: proxy.grants("login"), 10)[0]
    t.check(bool(login["refresh"]) and bool(login["expires_ms"]),
            f"the app's password login asked for and got a refresh token (access token {short(login['access'])} "
            f"lives {login['expires_ms']} ms)")
    name = f"Refresh room {secrets.token_hex(2)}"
    steps.open_room(t, app, alice, bob, name)
    for dates in DATE_MODES:
        proxy.dates = dates
        t.note(f"round with the server's Date {DATE_WORDS[dates]}")
        app = a10_round(t, server, proxy, app, alice, bob, name, device, texts, agents, takeovers)
    logins = proxy.grants("login")
    t.check(len(logins) == 1, f"one password login in the whole run ({len(logins)}): nothing signed in again")

    # Neither token, nor the password, nor a message text in the unified log.
    words = proxy.all_secrets() + [alice.password] + texts
    leaked = log_leaks(t, [a.pid for a in t.apps] + agents, words)
    names = [short(w) if w in proxy.all_secrets() else ("the password" if w == alice.password else f"“{w}”")
             for w in leaked]
    t.check(not leaked, f"none of the {len(proxy.all_secrets())} access and refresh tokens, the password or the "
            f"{len(texts)} message texts appears in the app's or agent's unified log entries"
            + (f"; FOUND: {', '.join(names)}" if leaked else ""))

    # No token was used after it was replaced, no refresh token twice, no 401 answered to the app or the agent.
    stale = stale_use(proxy)
    t.check(not stale, "no access token was presented after a refresh replaced it" + (f": {stale}" if stale else ""))
    reused = refresh_reuse(proxy)
    t.check(not reused, f"each refresh token was presented once ({len(proxy.grants('refresh'))} refreshes)"
            + (f"; reused: {reused}" if reused else ""))
    others = [f"{r['method']} {r['path']} {r['errcode']}" for r in proxy.seen() if r["status"] == 401
              and r["errcode"] != "M_UNKNOWN_TOKEN"]
    t.note(f"other 401 answers (user-interactive auth offers): {others}")
    timing = refresh_timing(proxy)
    late = [f"token {x['token']} refreshed {x['after']:.1f} s after issue, lifetime {x['lifetime']:.0f} s, "
            f"{x['refused']} requests refused first ({x['first_refused']})" for x in timing if x["refused"]]
    schedule = ", ".join(f"{x['after']:.1f} s of {x['lifetime']:.0f}" for x in timing)
    t.check(not late, f"every refresh came before its token expired, so the server refused no request ({schedule})"
            + (f"; LATE: {late}" if late else ""))
    broken = refresh_schedule(proxy, takeovers)
    t.check(not broken, f"each token's first refresh came at half its lifetime (between {HALF_LIFE_BAND[0]:g} and "
            f"{HALF_LIFE_BAND[1]:g} of it), or, for a token issued without a readable Date (none, or two in one value), "
            f"within {TAKEOVER_PATIENCE:g} s of the first sync answer of another process that took the account over"
            + (f"; OFF: {broken}" if broken else ""))
    t.note(f"refreshes: {len(proxy.grants('refresh'))}, requests through the proxy: {len(proxy.seen())}")


def a10_round(t: Row, server: kit.Server, proxy: TokenProxy, app: kit.App, alice: matrix.User, bob: matrix.User,
              name: str, device: str, texts: List[str], agents: List[int], takeovers: List[float]) -> kit.App:
    """One round on `app`, signed in and showing `name`: the app refreshes and sends on its new token, quits, the agent
    takes over, refreshes and syncs alone, and the app is launched again on the agent's token; returns that launch."""

    def note_agent() -> None:
        pid = t.agent_pid()
        if pid and pid not in agents:
            agents.append(pid)

    note_agent()
    began = time.monotonic()
    held = proxy.issued[-1]

    # The app refreshes while it runs.
    refreshed = t.wait("the app to refresh its access token", lambda: proxy.grants("refresh", after=began), ACCESS_TTL * 3)[0]
    t.check(refreshed["presented"] == held["refresh"],
            f"the app refreshed {refreshed['at'] - held['at']:.1f} s after its token {short(held['access'])} was issued, "
            f"with that token's refresh token; new access token {short(refreshed['access'])}")
    expiry = held["at"] + held["expires_ms"] / 1000
    t.wait("the replaced access token's lifetime to end", lambda: time.monotonic() > expiry + 2, ACCESS_TTL * 2)
    code = rejected(held["access"], server.url)
    t.check(code is not None, f"the server now refuses the replaced access token ({code})")
    heard = f"bob after the refresh {secrets.token_hex(3)}"
    texts.append(heard)
    event = bob.send_text(t.room, heard)
    sent_bob = time.monotonic()
    reached = t.wait("a sync answer with bob's message to the app, on its refreshed token or in the poll it began before "
                     "the refresh", lambda: message_reached(proxy.seen(held["at"]), event,
                                                            [g["access"] for g in proxy.grants("refresh", after=began)],
                                                            held["access"], refreshed["at"]), 30)
    how = ("a sync on its refreshed token" if reached["token"] != held["access"] else
           f"the poll it began on the replaced token {reached['at'] - refreshed['at']:+.1f} s from the refresh")
    t.note(f"the app received bob's {event} {max(0.0, reached['done'] - sent_bob):.1f} s after he sent it, in {how}")
    steps.wait_transcript_shows(t, app, name, heard, timeout=20)
    said = f"alice after the refresh {secrets.token_hex(3)}"
    texts.append(said)
    sent_at = time.monotonic()
    sent = send_from_app(t, app, bob, said)
    send = [r for r in proxy.seen(sent_at) if r["method"] == "PUT" and "/send/" in r["path"] and r["status"] == 200]
    tokens = {g["access"] for g in proxy.grants("refresh", after=began)}
    t.check(bool(send) and all(r["token"] in tokens for r in send),
            f"the app sent “{said}” ({sent}) with a refreshed access token "
            f"({', '.join(short(r['token']) for r in send) or 'no send seen'})")
    never_asked_to_sign_in(t, app, "while the app ran")
    t.check(device in {d["device_id"] for d in alice.devices()}, f"the server still lists the app's device {device}")

    # Only the agent runs: it refreshes and goes on syncing.
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    app.quit()
    quit_at = time.monotonic()
    quit_wall = datetime.now()
    takeovers.append(quit_at)
    agent = t.wait("the agent launchd runs to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 60)
    note_agent()
    # The record as it stood when the request arrived: with tokens living 40 s and refreshed at 20 s, the app or the
    # agent may refresh between the check's last look and the agent's first request (OWNER A10, 2026-11-17 rerun).
    first_request = t.wait("the agent's first request with a token", lambda: first_request_after(proxy, quit_at), 60)
    standing, words = token_standing(proxy, first_request, quit_at)
    if standing == "stale":
        raise Fail(f"STALE TOKEN AFTER THE QUIT: the agent's first request ({first_request['method']} "
                   f"{first_request['path']} at {first_request['at'] - quit_at:+.1f} s) carried {words}")
    t.check(standing == "newest", f"the agent's first request carried the newest access token the server had issued: {words}")
    agent_refresh = t.wait("the agent to refresh the access token",
                           lambda: proxy.grants("refresh", after=quit_at), ACCESS_TTL * 3)[0]
    handed = newest_grant_before(proxy, agent_refresh["at"] - 1e-6) or proxy.issued[0]
    t.check(not app.alive() and agent_refresh["presented"] == handed["refresh"],
            f"with the app quit, the agent (pid {agent}) refreshed {agent_refresh['at'] - quit_at:.1f} s after the "
            f"quit with the refresh token the app last received; new access token {short(agent_refresh['access'])}")
    expiry = handed["at"] + (handed["expires_ms"] or 0) / 1000
    t.wait("the app's last access token's lifetime to end", lambda: time.monotonic() > expiry + 2, ACCESS_TTL * 2)
    t.check(rejected(handed["access"], server.url) is not None,
            f"the server now refuses the app's last access token {short(handed['access'])}")
    background = f"bob while only the agent runs {secrets.token_hex(3)}"
    texts.append(background)
    bob_sent = time.monotonic()
    event = bob.send_text(t.room, background)
    # A long poll keeps the token it was sent with, so the message may come on a poll that began before the agent's
    # refresh (2026-11-17 gate: "+2.0..24.4 s GET /sync 200 d1d35f6f holds the message"): any of the agent's syncs
    # after the quit counts, and a sync on a refreshed token is required on its own.
    try:
        t.wait("a sync answer with bob's message to the agent", lambda: synced_any(proxy, event, quit_at), 60)
        t.wait("a sync answer on a token the agent refreshed after the quit", lambda: synced_on_refreshed(proxy, quit_at), 60)
    except Fail as failure:
        gone = agent_gone(t, agent)
        raise Fail(f"{gone + '; ' if gone else ''}{failure}; bob's message was sent at +{bob_sent - quit_at:.1f} s and the wait gave up at "
                   f"+{time.monotonic() - quit_at:.1f} s; requests of the agent still open: {open_requests(proxy, quit_at) or 'none'}; "
                   f"{sync_story(proxy, quit_at, event)}; the agent (pid {agent}) {'serves the account' if gone is None else 'is gone'} and the "
                   f"store's writers are {sorted(t.store_writers())}; {exchanges_since(proxy, quit_at, event)}; the agent's log since "
                   f"the quit, last 30: {agent_log(t, agent, quit_wall)}") from failure
    t.note(f"the agent's sync received bob's {event}, and the agent synced on a token it refreshed after the quit")
    note_agent()

    # The app comes back on the agent's tokens.
    relaunched = time.monotonic()
    takeovers.append(relaunched)
    second = t.launch()
    t.wait("the relaunched app to hold the account store", lambda: set(t.store_writers()) == {second.pid}, 60)
    first_request = t.wait("the relaunched app's first request with a token", lambda: first_request_after(proxy, relaunched), 60)
    standing, words = token_standing(proxy, first_request, relaunched)
    if standing == "stale":
        raise Fail(f"STALE TOKEN AFTER THE RELAUNCH: the relaunched app's first request ({first_request['method']} "
                   f"{first_request['path']} at {first_request['at'] - relaunched:+.1f} s) carried {words}")
    t.check(standing == "newest", f"the relaunched app's first request carried the newest access token the server had issued: {words}")
    steps.wait_shows_anywhere(t, second, name, timeout=30)
    act(second, "select", f"role=AXCell;label={name}")
    steps.wait_open(t, second, name, 20)
    steps.wait_transcript_shows(t, second, name, background, timeout=30)
    back = f"alice after the relaunch {secrets.token_hex(3)}"
    texts.append(back)
    sent_at = time.monotonic()
    sent = send_from_app(t, second, bob, back)
    send = [r for r in proxy.seen(sent_at) if r["method"] == "PUT" and "/send/" in r["path"] and r["status"] == 200]
    agent_tokens = {g["access"] for g in proxy.grants("refresh", after=quit_at)}
    t.check(bool(send) and all(r["token"] in agent_tokens for r in send),
            f"the relaunched app sent “{back}” ({sent}) with a token refreshed after the quit "
            f"({', '.join(short(r['token']) for r in send) or 'no send seen'})")
    never_asked_to_sign_in(t, second, "after the relaunch")
    note_agent()
    return second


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


def download(user: matrix.User, mxc: str) -> bytes:
    """The bytes the server serves for `mxc`, fetched as `user` (authenticated media)."""
    import urllib.request

    server_name, media = mxc[len("mxc://"):].split("/", 1)
    req = urllib.request.Request(f"{user.base}/_matrix/client/v1/media/download/{server_name}/{media}")
    req.add_header("Authorization", "Bearer " + user.token)
    with urllib.request.urlopen(req, timeout=30) as answer:
        return answer.read()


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
    node = app.find(role="AXTextField", exact=label)
    return None if node is None else node.get("value", "")


NAME = "role=AXTextField;exact=Name"
SHARE = "role=AXCheckBox;label=Share my time zone"
PHOTO = "role=AXButton;exact=Profile photo"


def open_account_information(t: Row, app: kit.App, user: matrix.User) -> None:
    """Settings…, then the account's row (found by the user ID it reads, never by its place), then its Account
    information tab, which shows the Name field."""
    act(app, "menu", "Fabric/Settings…")
    listing = app.wait_for("the Settings window's list of sections", 20, role="AXList", label="Settings sections")
    rows = [n for n in app.tree() if n["path"].startswith(listing["path"] + "/") and n["role"] == "AXRow"]
    t.note(f"the Settings sidebar lists {len(rows)} rows, of which "
           f"{sum(1 for n in rows if n.get('title') or n.get('description'))} carry a label")
    row = t.wait(f"the Settings row of {user.user_id}", lambda: steps.settings_row(app, user.user_id), 20)
    act(app, "select", f"path={row}")
    app.wait_for(f"the account pane of {user.user_id}", 20, role="AXStaticText", label=user.user_id)
    act(app, "press", "role=AXButton;exact=Account information")
    app.wait_for("Account information's Name field", 20, role="AXTextField", exact="Name")


def photo_actions(app: kit.App) -> List[str]:
    node = app.find(role="AXButton", exact="Profile photo")
    return [a for a in (node or {}).get("actions", [])]


def fetched(proxy: TokenProxy, mxc: str, after: float) -> List[str]:
    """The app's requests for the media `mxc` (download or thumbnail) that arrived after `after`."""
    media = mxc.split("/")[-1]
    return [r["path"] for r in proxy.seen(after) if "/media/" in r["path"] and r["path"].endswith(media)
            and r["status"] == 200]


@row("B20", "Profile: display name, picture, time zone", unlocked=True)
def b20(t: Row) -> None:
    server = t.server()
    proxy = TokenProxy(server, t.instance.port_base + 9)
    try:
        b20_body(t, server, proxy)
    finally:
        proxy.close()


def b20_body(t: Row, server: kit.Server, proxy: TokenProxy) -> None:
    problems: List[str] = []

    def expect(what: str, predicate: Any, timeout: float, evidence: str) -> bool:
        """Waits for `predicate`; notes `evidence` when it holds, and the failure when it does not, then goes on, so
        one defect does not hide the next. The row fails at the end with every failure."""
        try:
            t.wait(what, predicate, timeout)
        except Fail as failure:
            problems.append(str(failure))
            t.note(f"FAILED: {failure}")
            return False
        t.note(evidence)
        return True

    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room(f"Profile room {secrets.token_hex(2)}", invite=[alice.user_id])
    alice.join(room)
    elsewhere = matrix.login(server.url, alice.localpart, alice.password, "ELSEWHERE")
    me = matrix.quote(alice.user_id)
    # A picture is already set when the app signs in: whether the app fetches that one tells a picture it never
    # downloads from a change it does not follow.
    first = upload(elsewhere, png(colour=b"\xe2\x7a\x2a"))
    elsewhere.call("PUT", f"/_matrix/client/v3/profile/{me}/avatar_url", {"avatar_url": first})
    # Choose Photo… answers this file from the test copy's chooser folder (FABRIC_SUITE_CHOOSE), so no open panel shows.
    source = t.folder / "photo-source"
    source.mkdir(exist_ok=True)
    chosen = source / "chosen.png"
    chosen.write_bytes(png(side=128, colour=b"\x1f\xb4\x5c"))
    app = t.launch(agent=False, extra_env=t.choose_files(chosen))
    steps.sign_in(t, app, Via(proxy.url), alice)
    app.wait_for("the main window", 30, role="AXRadioButton", label="Home")
    open_account_information(t, app, alice)
    expect("the app to fetch the picture set before it signed in", lambda: fetched(proxy, first, 0.0), 30,
           f"the picture set before sign-in ({first}) was fetched by the app "
           f"({', '.join(fetched(proxy, first, 0.0)[:2])})")

    # Display name: the app sets it, the server and bob see it; another session sets it, the field follows.
    name = f"Alice {secrets.token_hex(2)}"
    # The field takes the text only while it has the focus, as a person typing it would give it.
    act(app, "focus", NAME)
    act(app, "set", NAME, name)
    act(app, "action", NAME, "AXConfirm")
    expect("the server's profile to hold the name typed in the app",
           lambda: profile(bob, alice.user_id).get("displayname") == name, 30,
           f"Name “{name}” typed in Settings: the server's profile holds it")
    expect("bob's view of alice's member event to carry the new name",
           lambda: bob.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.member/{me}"
                            ).get("displayname") == name, 30,
           "alice's member event in the room, read by bob, carries it")
    other = f"Alice elsewhere {secrets.token_hex(2)}"
    elsewhere.call("PUT", f"/_matrix/client/v3/profile/{me}/displayname", {"displayname": other})
    expect(f"the Name field to show “{other}” set from another session",
           lambda: field_value(app, "Name") == other, 30,
           f"Name set to “{other}” by another session over the API: the app's Name field shows it")

    # Time zone: the app shares and stops sharing the Mac's; another session's change shows in the checkbox.
    zone = mac_time_zone()
    t.check(checkbox(app, "Share my time zone") is False,
            "Account information offers “Share my time zone”, off by default (tuwunel offers m.profile_fields)")
    act(app, "press", SHARE)
    expect(f"the server's profile to hold m.tz {zone}", lambda: profile(bob, alice.user_id).get("m.tz") == zone, 30,
           f"“Share my time zone” turned on in the app: the server's profile holds m.tz = {zone}, the Mac's zone")
    act(app, "press", SHARE)
    expect("the server's profile to drop m.tz", lambda: "m.tz" not in profile(bob, alice.user_id), 30,
           "turned off again in the app: the server's profile holds no m.tz")
    far = "Pacific/Auckland" if zone != "Pacific/Auckland" else "America/Lima"
    # The app reads the own profile again when Settings opens and when it becomes active, not while Settings stays
    # open (a field such as m.tz makes no member event to follow): another session's change shows once Account
    # information is opened again.
    elsewhere.call("PUT", f"/_matrix/client/v3/profile/{me}/m.tz", {"m.tz": far})
    act(app, "press", "role=AXButton;exact=Close")
    open_account_information(t, app, alice)
    if expect("the checkbox to show on after another session shared a time zone and Settings was opened again",
              lambda: checkbox(app, "Share my time zone") is True, 30,
              f"another session set m.tz = {far}: Account information opened again shows “Share my time zone” on"):
        elsewhere.call("DELETE", f"/_matrix/client/v3/profile/{me}/m.tz")
        act(app, "press", "role=AXButton;exact=Close")
        open_account_information(t, app, alice)
        expect("the checkbox to show off after another session removed m.tz and Settings was opened again",
               lambda: checkbox(app, "Share my time zone") is False, 30,
               "another session removed m.tz: Account information opened again shows the checkbox off")

    # Picture from another session: the app fetches it from the server (the picture itself is not readable through
    # Accessibility, so the proxy's record of the app's media requests is the outside view).
    set_at = time.monotonic()
    mxc = upload(elsewhere, png())
    elsewhere.call("PUT", f"/_matrix/client/v3/profile/{me}/avatar_url", {"avatar_url": mxc})
    expect("the app to fetch the picture another session set while it ran", lambda: fetched(proxy, mxc, set_at), 45,
           f"another session set the picture {mxc}: the app fetched it from the server "
           f"({', '.join(fetched(proxy, mxc, set_at)[:2])})")
    media = sorted({r["path"].split("/media/")[1].split("/")[0] for r in proxy.seen() if "/media/" in r["path"]})
    t.note(f"media requests the app made in the whole run, by kind: {media}")
    # Picture from the app: the photo's VoiceOver actions, as VoiceOver offers them (a press would pop up its menu,
    # which the runner never does). Choose Photo takes the chooser folder's file, the Photo sheet's Save uploads it;
    # Remove Photo clears it. The server's profile and bob's view of alice's member event are the outside view.
    actions = photo_actions(app)
    named = {a.split("\n")[0][len("Name:"):]: a for a in actions if a.startswith("Name:")}
    if "Choose Photo" not in named or "Remove Photo" not in named:
        problems.append(f"the profile photo, which has a picture, offers {actions} through Accessibility: not both of "
                        f"its actions Choose Photo and Remove Photo, so VoiceOver can neither choose nor remove one")
        raise Fail(" | ".join(problems))
    t.note(f"the profile photo offers {sorted(named)} as actions through Accessibility, besides {[a for a in actions if not a.startswith('Name:')]}")
    chose_at = time.monotonic()
    act(app, "action", PHOTO, named["Choose Photo"])

    def photo_window(tree: List[Dict[str, Any]]) -> Optional[str]:
        # The window of the Photo sheet: the one holding its picture, “Photo position”. An outside client lists a sheet
        # as a window of its own, and a window's index in the paths can change when a sheet opens, so neither a path
        # seen before nor an AXSheet ancestor tells the sheet's Save apart (as A7 finds its sheet's Continue).
        picture = next((n for n in tree if "Photo position" in (n.get("description") or "", n.get("title") or "")), None)
        return None if picture is None else picture["path"].split("/")[0] + "/"

    def photo_save() -> Optional[Dict[str, Any]]:
        tree = app.tree()
        window = photo_window(tree)
        if window is None:
            return None
        # The sheet's Save is named by its description (AXDescription), as every button of that window is
        # (`kit.named` takes a title or a description).
        return kit.find_named(tree, "AXButton", "Save", within=window)

    try:
        save = t.wait("the Photo sheet with its Save after Choose Photo", photo_save, 20)
    except kit.Fail:
        # What the app did with the action, step by step, as it logs it: the action taken, the chooser's answer, the
        # picture read or not, the sheet opened; and what the window says about the photo.
        steps_logged = [e.get("eventMessage", "")[:140] for e in t.log(
            f'processID == {app.pid} AND (eventMessage BEGINSWITH "profile photo:" OR eventMessage BEGINSWITH '
            f'"the suite\'s file chooser" OR eventMessage CONTAINS "request came with no window on screen")')]
        tree = app.tree()
        window = photo_window(tree)
        shown = [f"{n['role']} title={n.get('title')!r} description={n.get('description')!r}" for n in tree
                 if window is not None and n["path"].startswith(window) and n["role"] in ("AXButton", "AXStaticText", "AXSlider", "AXGroup")
                 and (n.get("title") or n.get("description"))]
        raise kit.Fail(f"the Photo sheet with its Save after Choose Photo did not happen within 20 s; the app logged "
                       f"{steps_logged or 'nothing of it'}; the sheet's window ({window or 'no element named Photo position'}) "
                       f"shows {shown}")
    t.note("Choose Photo took the chooser folder's file (no open panel) and opened the Photo sheet")
    act(app, "press", f"path={save['path']}")

    def uploaded() -> Optional[str]:
        held = profile(bob, alice.user_id).get("avatar_url")
        return held if held and held not in (first, mxc) else None

    if expect("the server's profile to hold the picture saved in the app", uploaded, 45,
              "the Photo sheet's Save: the server's profile holds a new picture"):
        saved = uploaded() or ""
        uploads = [r["path"] for r in proxy.seen(chose_at) if "/media/" in r["path"] and "upload" in r["path"]]
        kind = (lambda d: "PNG" if d.startswith(b"\x89PNG") else "JPEG" if d.startswith(b"\xff\xd8") else f"{d[:4]!r}")(
            download(elsewhere, saved))
        t.check(bool(uploads), f"the app uploaded it ({', '.join(uploads[:2])}) as {saved}, which the server serves as a {kind} image")
        expect("bob's view of alice's member event to carry the saved picture",
               lambda: bob.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.member/{me}"
                                ).get("avatar_url") == saved, 30,
               "alice's member event in the room, read by bob, carries the saved picture")
        actions = t.wait("the photo's Remove Photo action after the save", lambda: (lambda found: found or None)(
            [a for a in photo_actions(app) if a.startswith("Name:Remove Photo\n")]), 20)
        act(app, "action", PHOTO, actions[0])
        expect("the server's profile to hold no picture after Remove Photo",
               lambda: not profile(bob, alice.user_id).get("avatar_url"), 30,
               "Remove Photo in the app: the server's profile holds no picture")
        expect("bob's view of alice's member event to carry no picture",
               lambda: not bob.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.member/{me}"
                                    ).get("avatar_url"), 30,
               "alice's member event in the room, read by bob, carries no picture")
        # What a person then sees: a photo with nothing to remove, so its actions offer Choose Photo alone.
        expect("the profile photo to stop offering Remove Photo after it was removed",
               lambda: (lambda found: found and not any(a.startswith("Name:Remove Photo\n") for a in found))(
                   photo_actions(app)), 20,
               "after Remove Photo the profile photo offers Choose Photo and no Remove Photo: it shows no picture")
    if problems:
        raise Fail(" | ".join(problems))
