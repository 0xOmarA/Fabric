"""B12. Moderation: ignore (block) a user, kick, ban, unban, knock and approve, report.

The app signs in through a recording proxy in front of the row's tuwunel, so the row sees from outside every moderation
request the app makes and the server's answer to it (tuwunel keeps no report inbox; the proxy is where a report is seen
received). Everything else is read back from the server as the other users see it.

`B12_PARTS` (comma separated: ignore, moderate, power, report, knock) runs only those parts; the default is all. A part
whose control is not in the app is left out and named as such; a part that fails ends the row as failed, after the other
parts ran on a fresh launch.
"""

from __future__ import annotations

import http.client
import http.server
import json
import os
import secrets
import threading
import time
import urllib.parse
from typing import Any, Callable, Dict, List, Optional

import matrix
import rows_d5 as d5
import steps
from kit import App, Fail, Row, row

PARTS = ("moderate", "power", "report", "knock", "ignore")  # ignore last: only it relaunches the app
HOP_BY_HOP = {"connection", "keep-alive", "proxy-connection", "transfer-encoding", "te", "trailer", "upgrade", "host",
              "content-length"}
# Request paths whose bodies the proxy keeps (moderation, reports, knocks, the ignore list); nothing else is kept.
KEPT = ("/report", "/kick", "/ban", "/unban", "/invite", "/knock/", "/m.ignored_user_list", "/state/m.room.member/")


class Missing(Exception):
    """A control the part needs is not in the app; the part is left out and named."""


# MARK: The recording proxy


class Recorder:
    """A reverse proxy on the instance's port base + 5 in front of `upstream`: it forwards every request and keeps, for
    the moderation paths in `KEPT`, the method, path, JSON body and the server's status."""

    def __init__(self, t: Row, upstream: str):
        parsed = urllib.parse.urlparse(upstream)
        self.host, self.upstream_port = parsed.hostname or "127.0.0.1", parsed.port or 80
        self.port = t.instance.port_base + 5
        self.url = f"http://127.0.0.1:{self.port}"
        self.seen: List[Dict[str, Any]] = []
        self.lock = threading.Lock()
        recorder = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def _body(self) -> bytes:
                if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
                    data = b""
                    while True:
                        size = int(self.rfile.readline().strip().split(b";")[0], 16)
                        if size == 0:
                            self.rfile.readline()
                            return data
                        data += self.rfile.read(size)
                        self.rfile.readline()
                length = int(self.headers.get("Content-Length") or 0)
                return self.rfile.read(length) if length else b""

            def _forward(self) -> None:
                body = self._body()
                headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP_BY_HOP}
                upstream = http.client.HTTPConnection(recorder.host, recorder.upstream_port, timeout=120)
                try:
                    upstream.request(self.command, self.path, body=body or None, headers=headers)
                    answer = upstream.getresponse()
                    data = answer.read()
                    status = answer.status
                    reply_headers = [(k, v) for k, v in answer.getheaders() if k.lower() not in HOP_BY_HOP]
                except OSError:
                    self.send_error(502)
                    return
                finally:
                    upstream.close()
                path = urllib.parse.unquote(self.path.split("?")[0])
                if any(part in path for part in KEPT) and self.command in ("POST", "PUT"):
                    try:
                        parsed_body = json.loads(body or b"{}")
                    except ValueError:
                        parsed_body = None
                    with recorder.lock:
                        recorder.seen.append({"method": self.command, "path": path, "body": parsed_body,
                                              "status": status, "at": time.monotonic()})
                self.send_response(status)
                for key, value in reply_headers:
                    self.send_header(key, value)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = _forward

        class Quiet(http.server.ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                return  # the app dropping a connection (a cancelled long poll) is not the row's evidence

        self.server = Quiet(("127.0.0.1", self.port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)  # the row's clean-up stops it like its log watches

    def requests(self, match: Callable[[Dict[str, Any]], bool]) -> List[Dict[str, Any]]:
        with self.lock:
            return [r for r in self.seen if match(r)]

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


class Endpoint:
    """What `steps.sign_in` needs of a server: the address the app types."""

    def __init__(self, url: str):
        self.url = url


# MARK: Server-side reads


def member_event(reader: matrix.User, room: str, user_id: str) -> Optional[Dict[str, Any]]:
    """The current `m.room.member` event of `user_id` in `room` as `reader` sees the room's state: sender and content."""
    for event in reader.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state"):
        if event.get("type") == "m.room.member" and event.get("state_key") == user_id:
            return event
    return None


def ignored(user: matrix.User) -> List[str]:
    try:
        content = user.call("GET", f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/account_data/"
                                   "m.ignored_user_list")
    except matrix.MatrixError as error:
        if error.status == 404:
            return []
        raise
    return sorted(content.get("ignored_users", {}).keys())


# MARK: Window steps


def open_conversation(t: Row, app: App, name: str) -> None:
    steps.wait_shows_anywhere(t, app, name, timeout=60)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)


def send_command(t: Row, app: App, text: str) -> None:
    """Types `text` into the open conversation's composer and presses Send."""
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")


def show_details(t: Row, app: App, name: str, ready: Callable[[], Any], what: str) -> Any:
    """Opens the details of the open conversation `name` by pressing its name in the conversation header, unless they
    already show (`ready`). (View › Show Details does nothing in the suite bundle, which is never the active app, so the
    menu's action finds no key window.)"""
    if not ready():
        app.wait_for("the conversation header", 20, role="AXGroup", exact="Conversation header")
        button = steps.header_title(app.tree(), name)
        if button is None:
            raise Fail(f"the conversation header has no button named “{name}”")
        app.press(f"path={button['path']}")
    return t.wait(what, ready, 30)


def profile_more(app: App) -> Optional[Dict[str, Any]]:
    """The More button of the person's profile panel (the AXGroup "Profile"); the conversation header and the composer
    have More buttons of their own."""
    tree = app.tree()
    profile = next((n for n in tree if n["role"] == "AXGroup" and "Profile" in (n.get("title"), n.get("description"))),
                   None)
    if profile is None:
        return None
    return next((n for n in tree if n["path"].startswith(profile["path"] + "/") and n["role"] == "AXButton"
                 and "More" in (n.get("title"), n.get("description"))), None)


def menu_item(app: App, starts: str) -> Optional[Dict[str, Any]]:
    """The enabled item starting with `starts` of the open menu: an AppKit menu's item names itself by its title, a menu
    card's (the person's More menu since the menus became cards, 2026-11-27) by its description."""
    for node in app.tree():
        name = node.get("title") or node.get("description") or ""
        if node["role"] == "AXMenuItem" and name.startswith(starts) and node.get("enabled", True):
            return node
    return None


def open_menu(t: Row, app: App, query: str, item: str, timeout: float = 15) -> Dict[str, Any]:
    """Presses the button `query` that pops up a menu and waits for its item starting with `item`. A pop-up menu runs its
    own tracking loop inside the press, so Accessibility may answer the press only after the menu closed (a timeout,
    -25204); the item is found in the open menu either way."""
    result = app.ax("press", query, check=False)
    if result.returncode not in (0, 4):
        raise Fail(f"axdrive press {query}: {result.stderr.strip()}")
    try:
        return t.wait(f"the menu item “{item}…”", lambda: menu_item(app, item), timeout)
    except Fail:
        tree = app.tree()
        shown = [(n["role"], n.get("title") or n.get("description"), n.get("enabled")) for n in tree
                 if n["role"] in ("AXMenuItem", "AXMenu") or n.get("identifier") == "fabric.menu-card"][:20]
        raise Fail(f"the menu item “{item}…” did not show within {timeout:g} s after pressing {query} "
                   f"(answer {result.returncode}: {result.stderr.strip()[:80]}); menus and items shown: {shown}") from None


def person_menu(t: Row, app: App, dm_name: str, item: str) -> Dict[str, Any]:
    """The ⋮ More menu of the person in the one-to-one conversation `dm_name` (View › Show Details opens their profile),
    open, with its item starting with `item` found."""
    open_conversation(t, app, dm_name)
    more = show_details(t, app, dm_name, lambda: profile_more(app), "the person's profile with its More button")
    return open_menu(t, app, f"path={more['path']}", item)


def relaunch(t: Row, app: App) -> App:
    if app.alive():
        app.quit(timeout=60)
    return t.launch(agent=False)


# MARK: The row


class Scene:
    """The row's people and rooms, made over the API before the app signs in."""

    def __init__(self, t: Row):
        self.t = t
        self.server = t.server()
        self.proxy = Recorder(t, self.server.url)
        server = self.server
        self.alice, self.bob, self.carol = server.register("alice"), server.register("bob"), server.register("carol")
        self.dave = server.register("dave")
        tag = secrets.token_hex(2)
        # The moderated room: alice made it, so she holds power 100; bob and carol are members.
        self.room_name = f"Moderated {tag}"
        self.room = self.alice.create_room(self.room_name, invite=[self.bob.user_id, self.carol.user_id])
        self.bob.join(self.room)
        self.carol.join(self.room)
        # carol's room: alice is a plain member (power 0), so she may neither remove nor ban.
        self.low_name = f"Carol's room {tag}"
        self.low = self.carol.create_room(self.low_name, invite=[self.alice.user_id, self.bob.user_id])
        self.alice.join(self.low)
        self.bob.join(self.low)
        # The one-to-one conversation with bob, listed in alice's m.direct: its details are bob's profile.
        self.dm_name = f"Bob direct {tag}"
        self.dm = self.bob.create_room(self.dm_name, invite=[self.alice.user_id], direct=True)
        self.alice.join(self.dm)
        self.alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(self.alice.user_id)}/account_data/m.direct",
                        {self.bob.user_id: [self.dm]})
        # The ignore part's own room, which no moderation part touches: bob and carol stay in it.
        self.quiet_name = f"Quiet {tag}"
        self.quiet = self.alice.create_room(self.quiet_name, invite=[self.bob.user_id, self.carol.user_id])
        self.bob.join(self.quiet)
        self.carol.join(self.quiet)
        self.bob_old = f"bob before the block {secrets.token_hex(3)}"
        self.carol_old = f"carol before the block {secrets.token_hex(3)}"
        self.bob.send_text(self.quiet, self.bob_old)
        self.carol.send_text(self.quiet, self.carol_old)


def privacy_settings(t: Row, app: App) -> None:
    """Fabric › Settings… › Privacy & Security, its Blocked people card shown. The pane's row is found by the name it
    reads, never by its place in the list, which changes whenever the list gains a row."""
    if steps.shows_anywhere(app, "Blocked people"):
        return
    app.menu("Fabric/Settings…")
    app.wait_for("the Settings window's pane list", 30, role="AXList", label="Settings sections")
    steps.select_settings_row(t, app, "Privacy & security")
    steps.wait_shows_anywhere(t, app, "Blocked people", timeout=20)


def press_opening(t: Row, app: App, selector: str, title: str) -> None:
    """Presses `selector`, whose action opens a sheet or a form at once; an answer that leaves open whether the press
    happened (`d5.AMBIGUOUS_PRESS`, -25204 or -25205 from the replaced element) is noted and left to the next step's
    wait for what the press opens, as D5 does; any other failure fails the row."""
    result = app.ax("press", selector, check=False, quick=True)
    if result.returncode == 0:
        return
    detail = result.stderr.strip()
    if result.returncode == 4 and detail in d5.AMBIGUOUS_PRESS:
        t.note(f"pressing “{title}” answered {detail}; the next step shows whether it was pressed")
        return
    raise Fail(f"pressing “{title}”: {detail}")


def part_ignore(t: Row, s: Scene, app: App) -> App:
    """Block bob in Settings › Privacy & Security: his messages leave the window and stay away after a relaunch, the
    ignore list is on the server; Unblock brings them back."""
    room = s.quiet_name
    open_conversation(t, app, room)
    steps.wait_transcript_shows(t, app, room, s.bob_old, timeout=30)
    steps.wait_transcript_shows(t, app, room, s.carol_old, timeout=30)
    privacy_settings(t, app)
    press_opening(t, app, "role=AXButton;label=Block Someone", "Block Someone…")
    app.wait_for("the Block someone sheet", 15, role="AXTextField", label="@name:example.org")
    app.set("role=AXTextField;label=@name:example.org", s.bob.user_id)
    sheet = app.wait_for("the sheet", 5, role="AXSheet")
    app.press(f"role=AXButton;exact=Block;path={block_button(app, sheet)}")
    t.wait("bob in alice's m.ignored_user_list on the server", lambda: s.bob.user_id in ignored(s.alice), 30)
    t.note(f"Block Someone… {s.bob.user_id} → the server holds m.ignored_user_list {ignored(s.alice)}")
    unblock = app.wait_for("bob listed under Blocked people with Unblock", 30, role="AXButton", label="Unblock")
    t.note(f"Blocked people lists bob with “{unblock.get('description') or unblock.get('title')}”")

    # Each absence below is read in the transcript of the open conversation, in a read that also shows one of carol's
    # messages: a transcript not drawn or still loading proves nothing gone.
    steps.wait_transcript_lacks(t, app, room, [s.bob_old], s.carol_old,
                                "bob's earlier message to leave the transcript after the block, carol's staying")
    t.note("after the block bob's earlier message left the transcript; carol's stayed")
    bob_new = f"bob while blocked {secrets.token_hex(3)}"
    carol_new = f"carol while bob is blocked {secrets.token_hex(3)}"
    s.bob.send_text(s.quiet, bob_new)
    s.carol.send_text(s.quiet, carol_new)
    steps.wait_transcript_shows(t, app, room, carol_new, timeout=30)
    steps.transcript_lacks_for(t, app, room, [bob_new, s.bob_old], carol_new, "bob's message sent while blocked")
    t.note("bob's message sent while blocked never showed; carol's, sent after it, did")

    app = relaunch(t, app)
    open_conversation(t, app, room)
    # After the relaunch the transcript has loaded once both of carol's messages show in it, the older first.
    steps.wait_transcript_shows(t, app, room, s.carol_old, timeout=60)
    steps.wait_transcript_shows(t, app, room, carol_new, timeout=60)
    steps.transcript_lacks_for(t, app, room, [bob_new, s.bob_old], s.carol_old, "after a relaunch, bob's messages")
    t.check(s.bob.user_id in ignored(s.alice), "after a relaunch bob's messages stay away; carol's show; the server "
                                                "still lists bob as ignored")

    privacy_settings(t, app)
    unblock = app.wait_for("Unblock for bob under Blocked people", 30, role="AXButton", label="Unblock")
    app.press(f"path={unblock['path']}")
    t.wait("bob to leave alice's m.ignored_user_list on the server", lambda: s.bob.user_id not in ignored(s.alice), 30)
    t.note(f"“{unblock.get('description') or unblock.get('title')}” → the server's m.ignored_user_list is "
           f"{ignored(s.alice)}")
    steps.wait_transcript_shows(t, app, room, s.bob_old, timeout=60)
    steps.wait_transcript_shows(t, app, room, bob_new, timeout=30)
    t.note("after Unblock bob's messages, from before and during the block, show again")
    return app


def block_button(app: App, sheet: Dict[str, Any]) -> str:
    for node in app.tree():
        if node["path"].startswith(sheet["path"] + "/") and node["role"] == "AXButton" and \
                "Block" in (node.get("title"), node.get("description")):
            return node["path"]
    raise Fail("the Block someone sheet has no Block button")


def expect_member(t: Row, s: Scene, room: str, user: matrix.User, membership: str, reason: Optional[str],
                  what: str) -> None:
    def holds() -> Optional[Dict[str, Any]]:
        event = member_event(s.alice, room, user.user_id)
        if event and event["content"].get("membership") == membership:
            return event
        return None

    event = t.wait(f"{what}: {user.localpart}'s membership {membership} on the server", holds, 30)
    content = event["content"]
    t.check(event.get("sender") == s.alice.user_id and (reason is None or content.get("reason") == reason),
            f"{what}: the server's m.room.member of {user.user_id} is {membership}, sent by {event.get('sender')}, "
            f"reason “{content.get('reason', '')}”")


def part_moderate(t: Row, s: Scene, app: App) -> App:
    """In alice's room: /kick carol, /ban bob and /unban bob, each with its reason, read back from the server."""
    open_conversation(t, app, s.room_name)
    kick_reason, ban_reason = f"kick reason {secrets.token_hex(3)}", f"ban reason {secrets.token_hex(3)}"
    send_command(t, app, f"/kick {s.carol.user_id} {kick_reason}")
    expect_member(t, s, s.room, s.carol, "leave", kick_reason, "/kick")
    send_command(t, app, f"/ban {s.bob.user_id} {ban_reason}")
    expect_member(t, s, s.room, s.bob, "ban", ban_reason, "/ban")
    send_command(t, app, f"/unban {s.bob.user_id}")
    expect_member(t, s, s.room, s.bob, "leave", None, "/unban")
    return app


def part_power(t: Row, s: Scene, app: App) -> App:
    """In carol's room alice holds power 0: /kick and /ban are refused in the window and nothing reaches the server."""
    open_conversation(t, app, s.low_name)
    for command, notice in (("kick", "You can't remove people from this conversation."),
                            ("ban", "You can't ban people from this conversation.")):
        send_command(t, app, f"/{command} {s.bob.user_id} no power {secrets.token_hex(2)}")
        took = steps.wait_shows_anywhere(t, app, notice, timeout=20)
        t.note(f"/{command} without the power: the window says “{notice}” ({took:.1f} s)")
    time.sleep(2)  # what a refused command would have sent has had time to reach the proxy
    sent = s.proxy.requests(lambda r: s.low in r["path"] and r["path"].rsplit("/", 1)[-1] in ("kick", "ban"))
    t.check(not sent and s.bob.membership(s.low, s.bob.user_id) == "join",
            f"no kick or ban of carol's room reached the server ({len(sent)} requests); bob is still joined")
    return app


def report_form(t: Row, app: App, reason: str) -> None:
    # The form's words since 2d9a812027 (2026-11-21): the send button reads Report and the confirmation names the server.
    app.wait_for("the report form", 20, role="AXButton", exact="Report")
    app.set("role=AXTextField;label=Reason", reason)
    app.press("role=AXButton;exact=Report")
    steps.wait_shows_anywhere(t, app, "Your report was sent to", timeout=30)
    app.press("role=AXButton;exact=Done")
    close_sheets(t, app)


def close_sheets(t: Row, app: App) -> None:
    """Closes the sheets over the main window (the details sheet) with their own Close buttons, innermost first."""
    for _ in range(3):
        sheets = [n for n in app.tree() if n["role"] == "AXSheet"]
        if not sheets:
            return
        inner = max(sheets, key=lambda n: n["path"].count("/"))
        close = next((n for n in app.tree() if n["path"].startswith(inner["path"] + "/") and n["role"] == "AXButton"
                      and "Close" in (n.get("title"), n.get("description"))), None)
        if close is None:
            raise Fail(f"the sheet {inner['path']} has no Close button")
        app.press(f"path={close['path']}")
        t.wait("the sheet to close", lambda: not any(n["path"] == inner["path"] and n["role"] == "AXSheet"
                                                     for n in app.tree()), 15)


def expect_report(t: Row, s: Scene, path: str, reason: str, what: str) -> None:
    found = t.wait(f"{what} at the server", lambda: s.proxy.requests(
        lambda r: r["path"] == path and (r["body"] or {}).get("reason") == reason), 30)
    t.check(all(r["status"] == 200 for r in found) and len(found) == 1,
            f"{what}: the server received POST {path} with the typed reason, once, and answered {found[0]['status']}")


def advertised_versions(s: Scene) -> List[str]:
    """The versions the server advertises to the app: `GET /_matrix/client/versions` through the row's proxy."""
    connection = http.client.HTTPConnection("127.0.0.1", s.proxy.port, timeout=30)
    try:
        connection.request("GET", "/_matrix/client/versions")
        return list(json.loads(connection.getresponse().read() or b"{}").get("versions") or [])
    finally:
        connection.close()


def advertises(versions: List[str], minor: int) -> bool:
    """Whether `versions` holds v1.`minor` or a later v1 version (the gate DESIGN 3.13.10 sets on reports)."""
    for version in versions:
        major, _, rest = version.lstrip("v").partition(".")
        if major == "1" and rest.isdigit() and int(rest) >= minor:
            return True
    return False


def sheet_buttons(app: App) -> List[str]:
    """The buttons the open sheets offer, by their names, for the evidence of a control that did not show."""
    tree = app.tree()
    sheets = [n["path"] for n in tree if n["role"] == "AXSheet"]
    return [n.get("description") or n.get("title") or "" for n in tree
            if n["role"] == "AXButton" and any(n["path"].startswith(p + "/") for p in sheets)]


def part_report(t: Row, s: Scene, app: App) -> App:
    """Details › Report conversation… and the person's More › Report…, each with a reason, received by the server.
    Report conversation… is offered on a server that advertises v1.13, which defined reporting a room, and on no other
    (DESIGN 3.13.10); where the server lacks it, the row checks that the details offer none and leaves the part out."""
    versions = advertised_versions(s)
    room_reports = advertises(versions, 13)
    t.note(f"the server advertises {versions[-1] if versions else 'no versions'}: reporting a room "
           f"{'is' if room_reports else 'is not'} defined there")
    open_conversation(t, app, s.room_name)
    if not room_reports:
        show_details(t, app, s.room_name, lambda: app.find(role="AXRadioButton", label="Members"), "the details")
        offered = app.find(role="AXButton", label="Report conversation")
        t.check(offered is None, "the details offer no Report conversation… on a server without v1.13")
        close_sheets(t, app)
        raise Missing("the server does not advertise v1.13, so no room report is offered")
    try:
        report = show_details(t, app, s.room_name, lambda: app.find(role="AXButton", label="Report conversation"),
                              "Report conversation… in the details")
    except Fail as failure:
        raise Fail(f"{failure}; the server advertises {versions}; the sheet's buttons: {sheet_buttons(app)}") from failure
    room_reason = f"room report {secrets.token_hex(3)}"
    press_opening(t, app, f"path={report['path']}", "Report conversation…")
    report_form(t, app, room_reason)
    expect_report(t, s, f"/_matrix/client/v3/rooms/{s.room}/report", room_reason, "Report conversation…")
    item = person_menu(t, app, s.dm_name, "Report")
    press_opening(t, app, f"path={item['path']}", "Report… on bob")
    user_reason = f"user report {secrets.token_hex(3)}"
    report_form(t, app, user_reason)
    expect_report(t, s, f"/_matrix/client/v3/users/{s.bob.user_id}/report", user_reason, "Report… on bob")
    return app


APPROVE_LABELS = ("Approve", "Let In", "Accept", "Admit", "Allow")


def approve_control(app: App, name: str) -> Optional[Dict[str, Any]]:
    for node in app.tree():
        if node["role"] in ("AXButton", "AXMenuItem") and any(
                (node.get(k) or "").startswith(word) for word in APPROVE_LABELS for k in ("title", "description")):
            return node
    return None


def part_knock(t: Row, s: Scene, app: App) -> App:
    """dave asks to join alice's room (over the API); the window shows the request; alice approves it from the window and
    the server shows dave invited by her."""
    s.alice.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(s.room)}/state/m.room.join_rules/",
                 {"join_rule": "knock"})
    knock_reason = f"let me in {secrets.token_hex(2)}"
    s.dave.call("POST", f"/_matrix/client/v3/knock/{matrix.quote(s.room)}", {"reason": knock_reason})
    t.wait("dave's knock on the server", lambda: s.alice.membership(s.room, s.dave.user_id) == "knock", 20)
    open_conversation(t, app, s.room_name)
    took = steps.wait_shows_anywhere(t, app, "asked to join", timeout=30)
    t.note(f"the window shows dave's request (“asked to join”) {took:.1f} s after the knock")
    tab = show_details(t, app, s.room_name, lambda: app.find(role="AXRadioButton", label="Members"),
                       "the details' Members tab")
    app.press(f"path={tab['path']}")
    t.wait("dave among the members in the details", lambda: steps.shows_anywhere(app, "dave"), 20)
    control = approve_control(app, "dave")
    if control is None:
        near = [n.get("title") or n.get("description") for n in app.tree()
                if n["role"] in ("AXButton", "AXCell", "AXRow", "AXStaticText") and "dave" in
                ((n.get("title") or "") + (n.get("description") or "")).lower()]
        t.note(f"the Members tab shows dave as {near[:4]}")
        raise Missing("no control approves a request to join: the window offers no Approve/Let In/Accept for dave "
                      "(only typing /invite by hand)")
    app.press(f"path={control['path']}")
    expect_member(t, s, s.room, s.dave, "invite", None, f"“{control.get('title') or control.get('description')}”")
    return app


@row("B12", "Moderation: kick, ban, unban, knock and approve, report, ignore a user", unlocked=True)
def b12(t: Row) -> None:
    chosen = [p.strip() for p in os.environ.get("B12_PARTS", ",".join(PARTS)).split(",") if p.strip()]
    s = Scene(t)
    app = t.launch(agent=False)
    steps.sign_in(t, app, Endpoint(s.proxy.url), s.alice)
    parts = {"ignore": part_ignore, "moderate": part_moderate, "power": part_power, "report": part_report,
             "knock": part_knock}
    failed: List[str] = []
    left_out: List[str] = []
    for index, name in enumerate(chosen):
        t.note(f"— part {name}")
        try:
            app = parts[name](t, s, app)
        except Missing as missing:
            left_out.append(f"{name}: {missing}")
            t.note(f"LEFT OUT {name}: {missing}")
        except Fail as failure:
            failed.append(f"{name}: {failure}")
            t.note(f"FAILED part {name}: {failure}")
            if index + 1 < len(chosen):  # the next part starts from a fresh launch, whatever this one left open
                app = relaunch(t, app)
    secrets_in_log(t, s)
    if failed:
        raise Fail("; ".join(failed))
    if left_out:
        raise Fail("every part present passed, but these are not in the app: " + "; ".join(left_out))


def secrets_in_log(t: Row, s: Scene) -> None:
    """No message body or moderation reason of the row appears in the unified log of the row's processes."""
    words = [s.bob_old, s.carol_old]
    predicate = "(" + " OR ".join(f'eventMessage CONTAINS "{w}"' for w in words + ["kick reason ", "ban reason ",
                                                                                     "room report ", "user report "]) + ")"
    found = t.log(f'process == "Fabric" AND {predicate}')
    t.check(not found, f"the unified log of the app holds none of the row's message bodies or reasons "
                       f"({len(found)} entries" + (f": {found[0]['eventMessage'][:120]}" if found else "") + ")")
