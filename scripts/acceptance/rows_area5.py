"""A18, A19, G7, L4, E13: real-app checks of questions a reading audit could not settle
(`.build/audits/once-and-order-4.md`, "Area 5: real-app checks for part 3's open questions", items 1 to 5). Items 6
(a real sleep and wake) and 7 (the Mac's network taken away during a call) would put this Mac to sleep or change its
network, so they are not rows: docs/ACCEPTANCE.md says what a person does by hand for them. Item 8 needs no run.

A18 (item 1, H-1). Sign Out while the server is out of reach, with access tokens that expire meanwhile: once the server
is back, Fabric must end its device there. The row runs its own Synapse (access tokens of 2 minutes, refresh tokens of a
day), whatever `--server` says, since the case is Synapse's answer to `/logout` with an expired token (401 with
`soft_logout`); the relay in front of it is cut (`notify.CuttableLink`) before Sign Out and restored after 3 minutes.
Read: Synapse's log for `POST /logout` and its status, and the account's devices from another session: the app's device
must be gone within 2 minutes of the relay's return.

A19 (item 2, A-4). A re-authentication that fails half-way does not delete the device: the account is soft-logged-out
(refresh tokens of 2 s, as row A5 does), Sign In Again is answered with the password, and the proxy in front of the
server answers the first `/keys/query` after it with 502. The account's devices, read from another session, must still
list the app's device, and the window must not leave the account signed out for good.

G7 (item 3, C-6). After an ICE restart, WebRTC asks the TURN server with credentials that have not expired: the
homeserver hands out TURN credentials living 60 s (row G4's stand-in TURN listener records each authenticated
Allocate's USERNAME, "<expiry>:<user>"); the aiortc peer's call, answered with Join, connects, 70 s pass, the peer starts an ICE restart
(`negotiate` with `ice_restart`), and every Allocate after the restart must carry an expiry later than the restart.

L4 (item 4). A connection that died while the app was frozen does not hold its sync: the relay between the app and its
server gets a "dead" mode in which every open connection, and every new one, stays open and silent (`cut()` closes
them, which is not a dead connection). With a `/sync` long poll in flight, the relay goes dead, the app is frozen for
120 s (SIGSTOP, as row E8's stand-in for sleep), the relay comes back for new connections, the app is resumed: a new
connection carrying `/sync` must come within 35 s (the sync timeout and a margin). This shows the connection, not the
wake signal, which only a real sleep shows.

E13 (item 5). An add and a removal of the same notification in quick succession leave nothing behind: bob's message
is notified, and the moment usernoted delivers it, alice's other session sends a read receipt, so the app's next pass
removes what the previous pass added; 20 times. The order of `Delivering` and `_removeDelivered: Removed` per
identifier is read from usernoted's log, and Notification Center's list 5 s later must hold none of them. A
notification row: it waits for the test identity's permission like E1 to E12.
"""

from __future__ import annotations

import http.server
import re
import secrets
import socket
import threading
import time
import urllib.parse
from typing import Any, Dict, List, Optional

import callpeer
import kit
import matrix
import notify
import rows_a4_a5 as a5
import rows_e as erows
import rows_g as grows
import steps
from kit import Fail, Row, row


def own_synapse(t: Row, extra: List[str]) -> kit.SynapseServer:
    """A Synapse of the row's own on the instance's next port, whatever server the run was asked for."""
    server = kit.SynapseServer(t.folder / f"synapse{len(t.servers)}", t.instance.port_base + len(t.servers), extra)
    t.servers.append(server.start())
    return server


class Via:
    """The address the app types at sign-in, when it is a relay's."""

    def __init__(self, url: str):
        self.url = url


# MARK: A18


LOGOUT = re.compile(r'Processed request: .* (\d{3}) "POST /_matrix/client/[^ "]*/logout HTTP')
# Seconds A18 waits for the device to go once the relay is back: the server logout retries under the `mustSucceed`
# profile, each wait a uniformly random share of min(300 s, 2^attempt s) (RetryPolicy.backoff), and while the relay is cut
# every attempt is refused at once, so the attempt after the relay returns comes at most 300 s after the last refused
# one, which was before the return; 30 s more for the request and Synapse's answer. 120 s (until 11-27) passed in about
# 63 runs in 100 on any commit: after 3 minutes cut the next wait is up to 128 or 256 s.
LOGOUT_AFTER_RETURN = 330


@row("A18", "Sign Out while the server is out of reach ends the device once it is back", unlocked=True)
def a18(t: Row) -> None:
    server = own_synapse(t, ["refreshable_access_token_lifetime: 2m", "refresh_token_lifetime: 1d"])
    alice = server.register("alice")
    link = notify.CuttableLink(t, server, t.instance.port_base + 7)
    app = t.launch(agent=False)
    device, _ = a5.signed_in_account(t, app, Via(link.url), alice)
    t.check(device in [d["device_id"] for d in alice.devices()], f"Synapse lists the app's device {device}")
    a5.open_account_information(t, app, alice, "Sign Out…")
    link.cut()
    cut_at = time.monotonic()
    a5.press_text(t, app, "Sign Out…")
    a5.confirm(t, app, "Sign Out")
    t.note("the relay to Synapse was cut, then Sign Out… was confirmed")
    t.wait("3 minutes with the server out of reach (the 2-minute access token expires)",
           lambda: time.monotonic() - cut_at > 180, 200, interval=5)
    link.restore()
    back = time.monotonic()
    t.note("the relay is back")
    try:
        t.wait(f"Synapse to drop the app's device {device}",
               lambda: device not in [d["device_id"] for d in alice.devices()], LOGOUT_AFTER_RETURN, interval=2)
        t.note(f"Synapse dropped the device {time.monotonic() - back:.0f} s after the server came back")
    finally:
        answers = [m.group(1) for m in LOGOUT.finditer(server.log_text())]
        journal = [e.get("eventMessage", "")[:160] for e in t.log('eventMessage CONTAINS "journal"')][-3:]
        t.note(f"Synapse's answers to POST /logout: {answers or 'none'}; the app's last journal lines: {journal or 'none'}")


# MARK: A19


class FaultProxy:
    """A reverse proxy on the instance's port base + 8 in front of `upstream` that forwards everything, except that it
    answers the first request whose path contains `fail_path` with `status`, once armed (`arm`)."""

    def __init__(self, t: Row, upstream: str):
        parsed = urllib.parse.urlparse(upstream)
        self.host, self.upstream_port = parsed.hostname or "127.0.0.1", parsed.port or 80
        self.port = t.instance.port_base + 8
        self.url = f"http://127.0.0.1:{self.port}"
        self.armed: Optional[tuple] = None
        self.failed: List[str] = []
        self.lock = threading.Lock()
        proxy = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def _forward(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                with proxy.lock:
                    armed = proxy.armed
                    if armed and armed[0] in self.path:
                        proxy.armed = None
                        proxy.failed.append(f"{self.command} {self.path}")
                if armed and armed[0] in self.path:
                    data = b'{"errcode":"M_UNKNOWN","error":"the row\'s proxy answered 502"}'
                    self.send_response(armed[1])
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                    return
                import http.client
                upstream = http.client.HTTPConnection(proxy.host, proxy.upstream_port, timeout=120)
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

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = _forward

        class Quiet(http.server.ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                return

        self.server = Quiet(("127.0.0.1", self.port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    def arm(self, path: str, status: int) -> None:
        with self.lock:
            self.armed = (path, status)

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


@row("A19", "A re-authentication that fails half-way keeps the device", unlocked=True)
def a19(t: Row) -> None:
    server = t.server()
    proxy = FaultProxy(t, server.url)
    bob = server.register("bob")
    app = t.launch(agent=False)
    a5.token_lifetimes(server, "40s", "2s")
    device, _ = a5.signed_in_account(t, app, Via(proxy.url), bob)
    t.wait("the server to refuse the app's expired refresh token", lambda: a5.refresh_refused(server), 120)
    # The window says why in the sentence of a refused renewal (since token-refresh-3; A5 waits for the same card):
    # the access token's 20 s left plus the long poll's 30 s, and 40 s for a loaded Mac.
    app.wait_for("the window's “stopped renewing” card", 90, label=a5.SESSION_RENEWAL_STOPPED)
    a5.token_lifetimes(server, "1d", "1d")
    a5.press_text(t, app, "Sign In Again")
    app.wait_for("the Sign in again sheet", 60, label="Sign in again")
    asked_at = int(time.time() * 1000)
    proxy.arm("/keys/query", 502)
    a5.set_text(t, app, "Password", bob.password, secure=True)
    a5.press_any(t, app, ["Sign In", "Continue"])
    t.wait("the proxy to answer the app's first /keys/query after Sign In Again with 502", lambda: proxy.failed, 60)
    t.note(f"the proxy answered {proxy.failed[0]} with 502")
    other = matrix.login(server.url, bob.user_id, bob.password, "RUNNER2")
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        if device not in [d["device_id"] for d in other.devices()]:
            raise Fail(f"the server no longer lists the app's device {device} after a re-authentication whose "
                       f"/keys/query failed once: the person's history on this Mac would be lost for one failed request")
        time.sleep(1)
    t.note(f"15 s after the failed /keys/query the server still lists the app's device {device}")
    t.wait(f"device {device} to sync again", lambda: a5.last_seen(other, device) > asked_at, 90)
    t.check(not app.find(label=a5.SESSION_RENEWAL_STOPPED) and not app.find(label="Your session ended"),
            f"the window no longer says “{a5.SESSION_RENEWAL_STOPPED}” nor “Your session ended”: the failed request "
            f"was retried, not taken as the end")


# MARK: G7


@row("G7", "After an ICE restart WebRTC asks the TURN server with credentials that have not expired", unlocked=True)
def g7(t: Row) -> None:
    """Fabric answers aiortc's call and later restarts ICE itself, after its TURN credentials (issued for 60 s) expired.

    On loopback a direct pair connects within a millisecond of the answer, and WebRTC, gathering once, stops gathering
    once a pair works: it never reaches its relay step, so no Allocate is sent and nothing about TURN can be seen. So
    the route between the two sides is cut (aiortc's ICE datagrams dropped, `cut_route`) while Fabric answers and while
    it restarts, and restored once WebRTC's authenticated Allocate reached the TURN stand-in: with no direct pair
    working, WebRTC goes on to the relay. aiortc 1.15 cannot restart ICE itself (`call_peer.py` cmd_negotiate), so the
    restart is Fabric's own, after a stand-in network change (`pathLost`, `pathRestored`)."""
    port = t.instance.port_base + 9
    stub = grows.TurnStub(port)
    t.cleanups.append(stub.stop)
    server = t.server(extra_config=grows.turn_settings(t, f"turn:127.0.0.1:{port}?transport=udp", "acceptance-turn", 60))
    alice, bob = server.register("alice"), server.register("bob")
    peer = callpeer.start(t, server, bob)
    app = t.launch(agent=False, extra_env=t.system_events())
    grows.sign_in(t, app, server, alice)
    room = grows.call_room(t, app, alice, bob)
    placed = peer.send("call", {"room": room, "video": False, "invitee": alice.user_id})
    app.wait_for("the header's Join", 15, role="AXButton", exact="Join")

    # Answer with no direct route, so WebRTC goes on to the relay.
    peer.send("cut_route")
    app.press("role=AXButton;exact=Join")
    first = t.wait("WebRTC's first authenticated Allocate", lambda: list(stub.usernames), 30)
    peer.send("restore_route")
    connected = callpeer.wait_phase(t, peer, "connected", 30, placed.get("call_id"))
    t.note(f"with the route cut while Fabric answered, the first Allocates carried {first[:2]} (credentials living 60 s); "
           f"the call connected once the route was restored")

    started = time.monotonic()
    t.wait("70 s, past the credentials' lifetime", lambda: time.monotonic() - started > 70, 80, interval=5)

    # Fabric restarts ICE after a network change, again with no direct route.
    before = len(stub.usernames)
    peer.send("cut_route")
    t.system_note("pathLost")
    restart_at = time.time()
    t.system_note("pathRestored")
    after = t.wait("an authenticated Allocate after Fabric's ICE restart", lambda: stub.usernames[before:], 30)
    peer.send("restore_route")
    expiries = [int(name.split(":", 1)[0]) for name in after if name.split(":", 1)[0].isdigit()]
    stale = [e for e in expiries if e <= restart_at]
    t.check(bool(expiries) and not stale,
            f"after Fabric's ICE restart WebRTC sent {len(after)} authenticated Allocate(s) with expiries {expiries}, each "
            f"later than the restart ({restart_at:.0f}); stale ones: {stale or 'none'}")
    peer.send("hangup", {"reason": "user_hangup", "call_id": connected.get("call_id")})


# MARK: L4


class DeadLink(notify.CuttableLink):
    """A relay that can go dead: `dead()` keeps every open connection, and every new one, open and silent forever;
    `alive()` lets new connections through again (the dead ones stay dead). Each new connection's time and first
    request line are kept."""

    def __init__(self, t: Row, server: Any, port: int):
        self.dead_since: Optional[float] = None
        self.silenced: set = set()
        self.connections: List[Dict[str, Any]] = []
        super().__init__(t, server, port)

    def dead(self) -> None:
        with self.lock:
            self.dead_since = time.monotonic()
            self.silenced.update(id(c) for c in self.open)

    def alive(self) -> None:
        with self.lock:
            self.dead_since = None

    def _pipe(self, source: Any, sink: Any) -> None:
        with self.lock:
            if self.dead_since is not None:
                self.silenced.add(id(source))
            first = id(source) not in {c["id"] for c in self.connections}
        try:
            while True:
                data = source.recv(65536)
                if not data:
                    break
                with self.lock:
                    silent = id(source) in self.silenced or id(sink) in self.silenced
                    if first and not silent and data[:4] in (b"GET ", b"POST", b"PUT "):
                        line = data.split(b"\r\n", 1)[0].decode(errors="replace")
                        self.connections.append({"id": id(source), "at": time.monotonic(), "line": line})
                        first = False
                if silent:
                    continue
                sink.sendall(data)
        except OSError:
            pass
        if id(source) in self.silenced:
            return  # a dead connection is never closed by the relay
        for end in (source, sink):
            try:
                end.shutdown(self.socket.SHUT_RDWR)
            except OSError:
                pass


@row("L4", "A connection that died while the app was frozen does not hold its sync", unlocked=True)
def l4(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    link = DeadLink(t, server, t.instance.port_base + 7)
    app = t.launch(agent=False)
    steps.sign_in(t, app, Via(link.url), alice)
    t.wait("a /sync long poll through the relay", lambda: [c for c in link.connections if "/sync" in c["line"]], 60)
    link.dead()
    app.freeze()
    frozen = time.monotonic()
    try:
        t.wait("120 s with the app frozen and every connection dead",
               lambda: time.monotonic() - frozen > 120, 130, interval=5)
        link.alive()
    finally:
        app.resume()
    resumed = time.monotonic()
    found = t.wait("a new connection carrying /sync after the resume",
                   lambda: [c for c in link.connections if c["at"] > resumed and "/sync" in c["line"]], 120)
    took = found[0]["at"] - resumed
    t.check(took < 35, f"{took:.1f} s after the resume a new connection carried {found[0]['line'][:60]} (limit 35 s, "
                       f"the sync timeout and a margin); the dead connection did not hold the sync")


# MARK: E13


@row("E13", "A notification added and removed in quick succession leaves nothing behind", notifications=True,
     unlocked=True)
def e13(t: Row) -> None:
    server, alice, bob, app, log = erows.setup(t)
    room = erows.joined_room(t, alice, bob, f"Add and remove {secrets.token_hex(2)}", app=app)
    posts: List[Any] = []
    for index in range(20):
        holder: Dict[str, str] = {}
        post, sent = erows.notified(t, log, lambda: holder.setdefault(
            "event", bob.send_text(room, f"add then remove {index} {secrets.token_hex(2)}")), f"notification {index}")
        alice.call("POST", f"/_matrix/client/v3/rooms/{notify.quote(room)}/receipt/m.read/{notify.quote(holder['event'])}",
                   {})
        posts.append(post)
    settled = time.monotonic()
    t.wait("5 s after the last receipt", lambda: time.monotonic() - settled > 5, 10, interval=1)
    identifiers = [p.req for p in posts]
    left = [n["identifier"] for n in t.delivered() if n["identifier"] in identifiers]
    removals = {r.req: r.at for r in log.removals(0)}
    removed = set(removals)
    orders = [("delivered, then removed" if removals[p.req] >= p.at else "removed before it was delivered")
              if p.req in removals else "never removed" for p in posts]
    t.note(f"per notification, as usernoted logged them: {orders}")
    t.check(not left and all(i in removed for i in identifiers),
            f"20 notifications each delivered and then read on another session at once: usernoted removed "
            f"{sum(1 for i in identifiers if i in removed)} of 20, and Notification Center lists {len(left)} of them "
            f"5 s later ({left or 'none'})")
