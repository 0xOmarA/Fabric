"""K11, K12 and B25: what others can see never happens on a click that only brings Fabric forward, or on leaving a
field. Each settles a question the reading audits of 2026-11-15 left to a real-app check
(`.build/audits/reaches-others-and-silent-presses-2.md` to `-4.md`, "What I did not cover").

A test copy is never the active application, so every real click a row posts to it (`App.click`, mouse-down and
mouse-up at the element's middle, to the copy's own process) is a first click from another app. The rule: such a click
may bring Fabric forward and nothing else; it never sends, joins, saves or approves (`Sources/FabricUI/Shell/
FirstClick.swift`). Each part makes the real click, waits 3 s and reads the server (or the client) to see that nothing
happened, then presses the same control through Accessibility, as the person's second click would, and reads that it
then did happen: so the part shows both that the first click did nothing and that it was aimed at the right control.
Only a run with --may-come-forward (the lead's, when the owner said the Mac is free) makes K11's second click a real
click with the copy in front instead (`second_click`).

K11: SwiftUI buttons, which `FirstClick.swift` cannot list (row A16 covers Send and the editor's Save, row A17 Try
Again and Room Settings' Save Changes): Settings › Privacy & security › Create Identity (the app's own identity upload held back by the row's proxy, so
the account has none and the press is judged by what the window shows), the profile Photo sheet's Save, a message report's Send
Report, and the Allow of a connected program's request in Settings › Agents.

K12: leaving a field without Return sends and saves nothing: the Ask to Join message field in Browse Public Rooms, and
Settings' Name and Status fields (the person's own; leaving them used to save, the owner's rule is that only Return or
the field's own button does). The field is left the way Tab leaves it, by moving the keyboard to another element
through Accessibility (`axdrive focus`); a keystroke is never posted.

B25: a first click on a details row's label: "Join Earlier Conversation" in the details of a conversation that
replaced one alice never joined. The row is one button to VoiceOver, its label drawn inside it; the click must not join
the earlier conversation, and the same button pressed through Accessibility then joins it.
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
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

import os

import kit
import matrix
import mcp_client
import notify
import rows_a10_b20 as b20
import rows_a4_a5 as a5
import rows_a16 as a16
import rows_b11 as b11
import rows_b12 as b12
import steps
from kit import App, Fail, Row, row

REFUSAL_WAIT = 3.0
# Runs only the named parts of a row: `ROW:part name`, several joined by ";" (the gate runs K11's password part alone,
# first of all: `FABRIC_PARTS="K11:Create Identity"`). A part it leaves out reads NOT RUN in the row's notes.
PARTS_SETTING = "FABRIC_PARTS"


def chosen_parts(row_id: str, setting: Optional[str]) -> Optional[List[str]]:
    """The parts of `row_id` that `setting` names, or None when it names none of that row's (every part runs)."""
    named = [entry.split(":", 1) for entry in (setting or "").split(";") if ":" in entry]
    parts = [part.strip() for row_name, part in named if row_name.strip() == row_id]
    return parts or None


def autofill_texts(tree: List[Dict[str, Any]]) -> List[str]:
    """The texts of the copy's window tree that start as the system's password AutoFill list's do (`kit.AUTOFILL_NAMES`)."""
    return [seen for seen in (kit.autofill_seen(json.dumps(node)) for node in tree) if seen]


class Parts:
    """Runs a row's parts one after another; a failed part is noted and the next runs, the row failing at the end. With
    `FABRIC_PARTS` naming parts of this row, only those run."""

    def __init__(self, t: Row):
        self.t = t
        self.failures: List[str] = []
        self.only = chosen_parts(t.id, os.environ.get(PARTS_SETTING))

    def run(self, name: str, body: Callable[[], None]) -> None:
        if self.only is not None and name not in self.only:
            self.t.note(f"[{name}] NOT RUN: {PARTS_SETTING} runs only {self.only}")
            return
        try:
            body()
            self.t.note(f"[{name}] ok")
        except Fail as failure:
            self.failures.append(f"[{name}] {failure}")
            self.t.note(f"[{name}] FAILED: {failure}")

    def end(self) -> None:
        if self.failures:
            raise Fail(f"{len(self.failures)} part(s) failed: " + " ; ".join(self.failures))


def refused(t: Row, app: App, query: str, what: str, happened: Callable[[], Any]) -> None:
    """A real first click on `query`, then 3 s in which `happened` must stay false; fails naming `what` when it acted."""
    app.click(query)
    until = time.monotonic() + REFUSAL_WAIT
    while time.monotonic() < until:
        found = happened()
        if found:
            raise Fail(f"a real click on {what}, made from another app, acted ({found}): that click may only bring "
                       f"Fabric forward. {a16.what_the_click_met(app, query, control=True)}")
        time.sleep(0.25)
    t.note(f"a real click on {what} from another app did nothing in {REFUSAL_WAIT:g} s")


def second_click(t: Row, app: App, find: Callable[[], Optional[str]], what: str, happened: Callable[[], Any],
                 timeout: float = 30) -> bool:
    """The same real click as the refused first one, posted to the copy's own process again, now with the copy the
    active application and its window key, as a person's second click is: the copy is brought to the front first
    (`notify.raise_app`; a click posted to the copy never makes it active by itself) and the front is given back
    after. It must act (`happened`): a real click that does nothing where an Accessibility press acts is a button a
    person cannot click, an app fault of the first order, and fails the part saying so. Returns False, having clicked
    nothing, when the copy may not come forward (the default: only a run with --may-come-forward, after ten minutes
    without input, may; `notify.forward_refusal`); the caller then presses through Accessibility, and the proof that a
    real click reaches a SwiftUI button in a key window is the app's own tests'. `find` gives the control's query
    afresh."""
    try:
        before = notify.raise_app(app.pid)
    except kit.MayNotComeForward as refusal:
        t.note(f"the second real click on {what} was not made ({refusal}); pressed through Accessibility instead")
        return False
    try:
        t.wait("the copy to be the frontmost application", lambda: notify.int_frontmost() == app.pid, 10)
        query = t.wait(f"{what} found again", find, 15)
        app.click(query)
        try:
            found = t.wait(f"the second real click on {what}, with the copy in front, to act", happened, timeout,
                           interval=0.5)
        except Fail:
            met = a16.what_the_click_met(app, query, control=True)
            app.press(find() or query)
            try:
                t.wait(f"{what} pressed through Accessibility after the second real click did nothing", happened, timeout,
                       interval=0.5)
                pressed = "an Accessibility press on it then acted"
            except Fail:
                pressed = "an Accessibility press on it did not act either"
            raise Fail(f"APP FAULT, A BUTTON A PERSON CANNOT CLICK: a second real click on {what}, with the copy in "
                       f"front and its window key, did nothing in {timeout:g} s; {pressed}; {met}") from None
    finally:
        notify.give_back(before)
    t.note(f"a second real click on {what}, with the copy in front, acted ({found}); no Accessibility press was needed")
    return True


def png(side: int = 96) -> bytes:
    return b11.png(side)


def master_key(user: matrix.User) -> Optional[dict]:
    answer = user.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {user.user_id: []}})
    return (answer.get("master_keys") or {}).get(user.user_id)


def open_settings_pane(t: Row, app: App, pane: str) -> None:
    """Settings…, then the pane `pane` by its row's name (K6S proves each row reads and presses its name)."""
    b20.act(app, "menu", f"{kit.plist_value(app.row.bundle, 'CFBundleName')}/Settings…")
    app.wait_for("the Settings window's list of sections", 20, role="AXList", label="Settings sections")
    cell = t.wait(f"the Settings row “{pane}”", lambda: app.find(role="AXCell", exact=pane), 20)
    app.press(f"path={cell['path']}")


class Refuser:
    """A reverse proxy on the instance's port base + 8 in front of `upstream` that forwards everything except, while
    `held`, every request whose path contains one of `paths`, which it answers 502 (a server that cannot take it now,
    which the app retries at its own pace). Each refused request is kept as "METHOD path"."""

    def __init__(self, t: Row, upstream: str, paths: List[str]):
        parsed = urllib.parse.urlparse(upstream)
        self.host, self.upstream_port = parsed.hostname or "127.0.0.1", parsed.port or 80
        self.port = t.instance.port_base + 8
        self.url = f"http://127.0.0.1:{self.port}"
        self.paths = paths
        self.held = True
        self.refused: List[str] = []
        # Every request forwarded: (monotonic time, method, path, the body's bytes, the server's status).
        self.forwarded: List[tuple] = []
        # Every request as it arrived, before anything is read or forwarded, and every one that ended in an error:
        # (monotonic time, method, path, "Content-Length / Transfer-Encoding / Expect", the error or '').
        self.arrived: List[tuple] = []
        self.lock = threading.Lock()
        proxy = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def _reply(self, status: int, headers: List[Any], data: bytes) -> None:
                self.send_response(status)
                for key, value in headers:
                    self.send_header(key, value)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def _body(self) -> bytes:
                # A chunked body (the app's media upload) is read whole and sent on with its length, as rows_b12's
                # Recorder does; read by Content-Length alone it went on empty and the server waited for it.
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
                framing = " / ".join(f"{k} {self.headers.get(k)}" for k in ("Content-Length", "Transfer-Encoding", "Expect")
                                     if self.headers.get(k))
                with proxy.lock:
                    proxy.arrived.append((time.monotonic(), self.command, self.path.split("?")[0], framing, ""))
                try:
                    self._handle()
                except Exception as error:  # noqa: BLE001 - recorded as the evidence, then the connection ends
                    with proxy.lock:
                        proxy.arrived.append((time.monotonic(), self.command, self.path.split("?")[0], framing,
                                              f"{type(error).__name__}: {error}"))
                    raise

            def _handle(self) -> None:
                body = self._body()
                with proxy.lock:
                    refuse = proxy.held and any(p in self.path for p in proxy.paths)
                    if refuse:
                        proxy.refused.append(f"{self.command} {self.path.split('?')[0]}")
                if refuse:
                    self._reply(502, [("Content-Type", "application/json")],
                                b'{"errcode":"M_UNKNOWN","error":"the row\'s proxy holds this request back"}')
                    return
                upstream = http.client.HTTPConnection(proxy.host, proxy.upstream_port, timeout=120)
                try:
                    headers = {k: v for k, v in self.headers.items()
                               if k.lower() not in ("host", "connection", "transfer-encoding", "content-length")}
                    if body or self.command in ("POST", "PUT"):
                        headers["Content-Length"] = str(len(body))
                    upstream.request(self.command, self.path, body=body or None, headers=headers)
                    answer = upstream.getresponse()
                    data = answer.read()
                    kept = [(k, v) for k, v in answer.getheaders()
                            if k.lower() not in ("transfer-encoding", "connection", "content-length")]
                except OSError as error:
                    with proxy.lock:
                        proxy.arrived.append((time.monotonic(), self.command, self.path.split("?")[0], "",
                                              f"upstream {type(error).__name__}: {error}"))
                    self.send_error(502)
                    return
                finally:
                    upstream.close()
                with proxy.lock:
                    proxy.forwarded.append((time.monotonic(), self.command, self.path.split("?")[0], len(body),
                                            answer.status))
                self._reply(answer.status, kept, data)

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = _forward

        class Quiet(http.server.ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                return

        self.server = Quiet(("127.0.0.1", self.port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    def uploads(self, since: float) -> List[str]:
        """The media requests since `since`: each as it arrived (its framing headers, and its error if it ended in
        one), and each forwarded with the server's status."""
        with self.lock:
            came = [f"arrived {m} {p} [{f}]" + (f" ERROR {e}" if e else "") for at, m, p, f, e in self.arrived
                    if at >= since and "/media/" in p]
            went = [f"forwarded {m} {p} ({n} bytes) -> {st}" for at, m, p, n, st in self.forwarded
                    if at >= since and "/media/" in p]
        return came + went

    def since(self, at: float) -> List[str]:
        """Every request that arrived since `at`, as "METHOD path", for the evidence."""
        with self.lock:
            return [f"{m} {p}" for t0, m, p, f, e in self.arrived if t0 >= at and not e]

    def release(self) -> None:
        with self.lock:
            self.held = False

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


# The cross-signing upload the app's silent set-up at sign-in makes; held back so Settings offers Create Identity.
IDENTITY_UPLOAD = "/keys/device_signing/upload"


def secure_field(app: App) -> Optional[Dict[str, Any]]:
    """The secure text field of a password sheet, whatever its label (the Create Identity part's "Enter your password to
    continue." sheet), or None."""
    return next((n for n in app.tree() if n["role"] == "AXTextField" and n.get("subrole") == "AXSecureTextField"), None)


def nearest_button(app: App, element: Dict[str, Any], titles: tuple) -> Optional[Dict[str, Any]]:
    """Walking out from `element`, the first enclosing element that holds a button named one of `titles` gives it."""
    tree = app.tree()
    parts = element["path"].split("/")
    for scope in ("/".join(parts[:i]) for i in range(len(parts) - 1, 0, -1)):
        for title in titles:
            found = kit.find_named(tree, "AXButton", title, within=scope)
            if found is not None:
                return found
    return None


def identity_view(app: App) -> Dict[str, Any]:
    """What the Settings window shows of Create Identity, from one read: the button (its enabled state; absent when
    gone), the sheets and progress indicators anywhere, and the texts of the Settings window."""
    tree = app.tree()
    listing = next((n for n in tree if n["role"] == "AXList" and kit.named(n, "Settings sections")), None)
    window = (listing["path"].split("/")[0] + "/") if listing else None
    button = next((n for n in tree if n["role"] == "AXButton" and kit.named(n, "Create Identity")
                   and (window is None or n["path"].startswith(window))), None)
    return {
        "button": None if button is None else bool(button.get("enabled", True)),
        "sheets": sorted(kit.name_of(n) for n in tree if n["role"] == "AXSheet"),
        "progress": sorted(n["path"] for n in tree if n["role"] in ("AXProgressIndicator", "AXBusyIndicator")),
        "texts": sorted({x for n in tree if window and n["path"].startswith(window) and n["role"] == "AXStaticText"
                         for x in (n.get("value"), kit.name_of(n)) if x}),
    }


def visible_effect(before: Dict[str, Any], now: Dict[str, Any]) -> Optional[str]:
    """What a Create Identity press changed in the window since `before`, or None: the button disabled or gone, a sheet,
    a progress indicator, or a new or vanished text in the Settings window."""
    changes = []
    if now["button"] != before["button"]:
        changes.append("the button " + ("is gone" if now["button"] is None else
                                       "is disabled" if not now["button"] else "is enabled again"))
    if now["sheets"] != before["sheets"]:
        changes.append(f"sheets {now['sheets']}")
    if len(now["progress"]) > len(before["progress"]):
        changes.append("a progress indicator")
    added = sorted(set(now["texts"]) - set(before["texts"]))
    gone = sorted(set(before["texts"]) - set(now["texts"]))
    if added or gone:
        changes.append(f"texts added {added[:3]}, gone {gone[:3]}")
    return "; ".join(changes) or None


# MARK: K11


@row("K11", "A first click from another app on a SwiftUI button does nothing others see", unlocked=True)
def k11(t: Row) -> None:
    # A mode, off by default: FABRIC_K11_LAUNCH_ARGUMENTS=off launches the copy without the shared AutoFill launch
    # arguments, so the row shows whether the copy's own in-process switch (SuiteAutoFillChoice) alone keeps the system's
    # AutoFill list away from its password sheet. Run only after the row has passed with them.
    if os.environ.get("FABRIC_K11_LAUNCH_ARGUMENTS") == "off":
        t.without_suite_arguments("FABRIC_K11_LAUNCH_ARGUMENTS=off: the copy's in-process AutoFill switch alone")
    server = t.server()
    proxy = b12.Recorder(t, server.url)
    # The app's own cross-signing set-up at sign-in is held back from the start, so the account has no identity and
    # Settings offers Create Identity; the app's retries are refused the same way until the row lifts it.
    held = Refuser(t, proxy.url, [IDENTITY_UPLOAD])
    alice, bob = server.register("alice"), server.register("bob")
    room_name = f"Reports {secrets.token_hex(2)}"
    room = bob.create_room(room_name, invite=[alice.user_id])
    alice.join(room)
    words = f"report me {secrets.token_hex(3)}"
    event = bob.send_text(room, words)
    chosen = t.folder / "photo-source" / "photo.png"
    chosen.parent.mkdir(exist_ok=True)
    chosen.write_bytes(png())
    app = t.launch(agent=True, extra_env=t.choose_files(chosen))
    steps.sign_in(t, app, b12.Endpoint(held.url), alice)
    parts = Parts(t)

    def report() -> None:
        b12.open_conversation(t, app, room_name)
        cell = t.wait(f"the message “{words}” in the transcript", lambda: a16.message_cell(app, words), 30)
        action = next((a for a in cell.get("actions", []) if a.startswith("Name:Report")), None)
        if action is None:
            raise Fail(f"the message offers no Report action through Accessibility: {cell.get('actions')}")
        kit.act_on_message(app, f"Report on “{words}”", lambda: a16.message_cell(app, words),
                           lambda query, found: app.ax("action", query, next(
                               (a for a in found.get("actions", []) if a.startswith("Name:Report")), action)),
                           last_seen=cell["path"])
        app.wait_for("the report form's Send Report", 20, role="AXButton", exact="Send Report")
        reason = f"report reason {secrets.token_hex(3)}"
        app.set("role=AXTextField;label=Reason", reason)
        path = f"/_matrix/client/v3/rooms/{room}/report/{event}"

        def sent() -> List[Dict[str, Any]]:
            return proxy.requests(lambda r: r["path"].startswith(f"/_matrix/client/v3/rooms/{room}/report"))

        refused(t, app, "role=AXButton;exact=Send Report", "Send Report in a message's report form", sent)
        clicked = second_click(t, app, lambda: "role=AXButton;exact=Send Report", "Send Report", sent)
        if not clicked:
            app.press("role=AXButton;exact=Send Report")
        found = t.wait("the report at the server after Send Report", sent, 30)
        t.check(found[0]["path"] == path and (found[0].get("body") or {}).get("reason") == reason,
                f"Send Report {'clicked again with the copy in front' if clicked else 'pressed through Accessibility'}: "
                f"the server received POST {found[0]['path']} with the typed reason")
        steps.wait_shows_anywhere(t, app, "Your report was sent", timeout=30)
        if app.find(role="AXButton", exact="Done"):
            app.press("role=AXButton;exact=Done")

    def photo_save() -> None:
        b20.open_account_information(t, app, alice)
        actions = b20.photo_actions(app)
        choose = next((a for a in actions if a.startswith("Name:Choose Photo")), None)
        if choose is None:
            raise Fail(f"the profile photo offers no Choose Photo action through Accessibility: {actions}")
        chose_at = time.monotonic()
        b20.act(app, "action", b20.PHOTO, choose)

        def sheet_save() -> Optional[Dict[str, Any]]:
            # As B20 finds it: the window that holds the sheet's picture, “Photo position” (an outside client lists the
            # sheet's elements under the Settings window, with no AXSheet above them), and in it the button named
            # Save, by its description (AXDescription) or its title.
            tree = app.tree()
            picture = next((n for n in tree if "Photo position" in (n.get("description") or "", n.get("title") or "")),
                           None)
            if picture is None:
                return None
            window = picture["path"].split("/")[0] + "/"
            return kit.find_named(tree, "AXButton", "Save", within=window)

        save = t.wait("the Photo sheet's Save", sheet_save, 20)

        def saved() -> Optional[str]:
            return b20.profile(bob, alice.user_id).get("avatar_url")

        refused(t, app, f"path={save['path']}", "the Photo sheet's Save", saved)
        clicked = second_click(t, app, lambda: (lambda n: f"path={n['path']}" if n else None)(sheet_save()),
                               "the Photo sheet's Save", saved, 45)
        if not clicked:
            app.press(f"path={(sheet_save() or save)['path']}")
        try:
            url = t.wait("the server's profile to hold the picture after Save", saved, 45)
        except Fail as failure:
            open_sheet = sheet_save() is not None
            logged = [e.get("eventMessage", "")[:140] for e in t.log(
                f'processID == {app.pid} AND (eventMessage BEGINSWITH "profile photo:" OR eventMessage CONTAINS "upload")')]
            asked = [r for r in held.since(chose_at) if "/sync" not in r][:12]
            raise Fail(f"{failure}; the media requests at the row's proxy since Choose Photo: "
                       f"{held.uploads(chose_at) or 'none'}; every other request then: {asked or 'none'}; the app "
                       f"logged {logged[-6:] or 'nothing of a profile photo or an upload'}; the Photo sheet is "
                       f"{'still open' if open_sheet else 'closed'}") from None
        t.note(f"Save {'clicked again with the copy in front' if clicked else 'pressed through Accessibility'}: the "
               f"server's profile holds {url}")

    def create_identity() -> None:
        # First of all, the gate's stop: no AutoFill list beside the copy (a tree read that meets one stops the row at
        # once, `kit.AutofillUp`; this says so when none is there).
        listed = autofill_texts(app.tree())
        t.check(not listed, kit.AUTOFILL_CLEAR if not listed else f"the system's AutoFill list is up in the copy's "
                                                                     f"window tree: {listed}")
        # Judged by what the window shows, never by request counts: the upload stays refused while the button is
        # judged, so neither the click nor the app's own retry can make the identity underneath the check.
        t.check(master_key(alice) is None, f"the account has no cross-signing identity on the server (its upload is "
                                           f"held back: {len(held.refused)} refused so far)")
        open_settings_pane(t, app, "Privacy & security")
        # While the app's own upload is refused its set-up is still publishing, and This Mac says "Setting up your
        # cross-signing identity…" with no button for up to a minute (IdentityOperations.publishingWait); only then is
        # Create Identity offered again, so the wait for it covers that minute.
        app.wait_for("Create Identity", 90, role="AXButton", exact="Create Identity")
        button = t.wait("Create Identity, enabled", lambda: (lambda b: b if b and b.get("enabled", True) else None)(
            kit.find_named(app.tree(), "AXButton", "Create Identity")), 30)
        before = identity_view(app)
        refused(t, app, f"path={button['path']}", "Settings' Create Identity",
                lambda: visible_effect(before, identity_view(app)))
        before = identity_view(app)
        pressed_at = time.monotonic()

        def create_button() -> Optional[str]:
            found = kit.find_named(app.tree(), "AXButton", "Create Identity")
            return f"path={found['path']}" if found else None

        def effect() -> Optional[str]:
            return visible_effect(before, identity_view(app))

        clicked = second_click(t, app, create_button, "Settings' Create Identity", effect, 10)
        if not clicked:
            app.press(create_button() or f"path={button['path']}")
        how = "clicked again with the copy in front" if clicked else "pressed through Accessibility"
        try:
            shown = t.wait(f"a visible effect of Create Identity {how} (its sheet, its progress, the button disabled, or "
                           f"its words)", effect, 10, interval=0.3)
        except Fail:
            raise Fail(f"APP FAULT, a silent press: Create Identity {how} shows nothing in 10 s while the server cannot "
                       f"take the upload ({len(held.refused)} refused): no sheet, no progress, the button unchanged and "
                       f"no new words") from None
        t.note(f"Create Identity {how} showed {shown} after {time.monotonic() - pressed_at:.1f} s, while the upload "
               f"was still held back")
        held.release()
        # Once the upload may go through, the identity may come from the press or from the app's own retry. A password
        # sheet while no identity exists is the press's own step and is answered. A password sheet while one already
        # exists would replace it: the row cancels it, checks the identity is unchanged, and fails the part (the
        # lead's decision of 2026-11-17 10:32). After the identity is there, the row watches 10 s more for that sheet.
        answered: List[float] = []
        state: Dict[str, Any] = {"key": None, "since": 0.0}

        def settled() -> Optional[dict]:
            field = secure_field(app)
            if field is not None:
                # First, before anything in the sheet is read or pressed: no system AutoFill list beside its field.
                kit.refuse_autofill(app, "while the password sheet is up")
            key = master_key(alice)
            if field is not None and key:
                first = list((key.get("keys") or {}).values())[:1]
                leave = nearest_button(app, field, ("Cancel", "Close"))
                if leave is not None:
                    app.press(f"path={leave['path']};role=AXButton")
                try:
                    t.wait("the password sheet to close after Cancel", lambda: secure_field(app) is None, 15)
                    closed = "cancelled the sheet"
                except Fail:
                    closed = (f"pressed {'its Cancel' if leave else 'nothing (no Cancel found in it)'} and the sheet "
                              f"stayed up")
                after = list(((master_key(alice) or {}).get("keys") or {}).values())[:1]
                raise Fail(f"APP: Create Identity asked for the password although an identity already existed; "
                           f"answering would have replaced it. The row {closed}; the server's master key "
                           f"{'is still' if after == first else 'CHANGED from'} {first}"
                           + ("" if after == first else f" to {after}"))
            if field is not None:
                app.set(f"path={field['path']}", alice.password)
                a5.press_any(t, app, ["Continue", "Confirm", "Sign In"], 15)
                answered.append(time.monotonic())
                return None
            if key and state["key"] is None:
                state["key"], state["since"] = key, time.monotonic()
            if state["key"] is not None and time.monotonic() - state["since"] >= 10 \
                    and not app.find(role="AXButton", exact="Create Identity"):
                return state["key"]
            return None

        key = t.wait("a cross-signing identity on the server, and 10 s after it no password sheet asking to replace it",
                     settled, 100, interval=1.0)
        t.wait("the Create Identity part's sheets to be gone", lambda: secure_field(app) is None
               and not steps.shows_anywhere(app, "Enter your password to continue"), 30)
        t.note(f"the upload let through{f' and {len(answered)} password sheet(s) answered while no identity existed' if answered else ''}: "
               f"the server holds alice's master key {list((key.get('keys') or {}).values())[:1]}, and no sheet of the "
               f"part is left up")

    def allow() -> None:
        client = mcp_client.connect(t, app)
        client.initialize()  # connect() starts the client; its calls need the handshake first
        code = mcp_client.first_refusal(t, client)
        sheet = mcp_client.review(t, app, code)
        understand = mcp_client._in_sheet(sheet, "AXCheckBox", "I understand")
        if understand is not None and str(understand.get("value")) != "1":
            app.press(f"path={understand['path']}")
        allow_node = t.wait("Allow to be enabled", lambda: (lambda s: next(
            (n for n in s["nodes"] if n["role"] == "AXButton" and mcp_client._label(n) == "Allow" and n.get("enabled")),
            None) if s else None)(mcp_client._sheet(app)), 15)

        # Approved means the client's list_accounts SUCCEEDS and lists alice; a refusal, a rate_limited answer or any
        # other error is not approved (a rate_limited answer once passed here for an approval). The probe asks no faster
        # than every 1.5 s and never before the answer's retry_after_seconds, so it is never limited itself.
        probe = mcp_client.ApprovalProbe(client, alice.user_id)

        def approved() -> Optional[str]:
            accounts = probe.approved()
            return f"list_accounts succeeded: {probe.answers[-1]}" if accounts else None

        refused(t, app, f"path={allow_node['path']}", "Allow on the program's request", approved)
        t.note(f"while the click was judged the client's list_accounts answered: {sorted(set(probe.answers))}")

        def allow_button() -> Optional[str]:
            sheet_now = mcp_client._sheet(app)
            found = next((n for n in (sheet_now or {}).get("nodes", []) if n["role"] == "AXButton"
                          and mcp_client._label(n) == "Allow" and n.get("enabled")), None)
            return f"path={found['path']}" if found else None

        clicked = second_click(t, app, allow_button, "Allow on the program's request", approved, 30)
        if not clicked:
            app.press(allow_button() or f"path={allow_node['path']}")
        try:
            t.wait("the client's list_accounts to succeed after Allow", approved, 60)
        except Fail as failure:
            raise Fail(f"{failure}; its answers: {probe.answers[-4:]}") from None
        t.note(f"Allow {'clicked again with the copy in front' if clicked else 'pressed through Accessibility'}: the "
               f"program's next call succeeded ({probe.answers[-1]})")

    parts.run("Send Report", report)
    parts.run("the Photo sheet's Save", photo_save)
    parts.run("Create Identity", create_identity)
    parts.run("Allow", allow)
    parts.end()


# MARK: K12


def displayname(reader: matrix.User, user: matrix.User) -> Optional[str]:
    return b20.profile(reader, user.user_id).get("displayname")


def status_msg(reader: matrix.User, user: matrix.User) -> Optional[str]:
    """`user`'s status text as `reader` gets it from the server (`GET /presence/{userId}/status`), as B19 reads it.

    The reader must share a room with `user`: tuwunel shows a person's presence only to themselves and to people who
    share a room with them, and answers anyone else 404 "Presence state for this user was not found"
    (src/api/client/presence.rs, `user_sees_user`), whatever the person set. To someone who shares a room it answers a
    person who never set a status as offline with no `status_msg` (a known local user's default), never 404. So a 404
    here means the read cannot see the person at all; it fails rather than read as "no status", which would make
    "left without Return saved nothing" hold whatever the app saved (K12, 2026-11-17 21:43: bob, who shared no room
    with alice, read 404 before and after Return)."""
    try:
        return reader.call("GET", f"/_matrix/client/v3/presence/{matrix.quote(user.user_id)}/status").get("status_msg")
    except matrix.MatrixError as error:
        if error.status == 404:
            raise Fail(f"{reader.user_id} cannot see {user.user_id}'s presence (404: the server shows it only to people "
                       f"who share a room with them): this read could not tell a saved status from none") from None
        raise


def left_unsaved(t: Row, app: App, field: str, other: str, value: str, what: str,
                 held: Callable[[], Optional[str]]) -> None:
    """Types `value` into `field`, moves the keyboard to `other` (as Tab does), and reads for 3 s that `held` (the
    server's value) did not become `value`; then AXConfirm (Return) on the field must save it."""
    app.ax("focus", field, check=False)
    app.set(field, value)
    moved = app.ax("focus", other, check=False)
    until = time.monotonic() + REFUSAL_WAIT
    while time.monotonic() < until:
        if held() == value:
            raise Fail(f"leaving {what} without Return saved “{value}” on the server: only Return or the field's own "
                       f"button may")
        time.sleep(0.25)
    t.note(f"{what}: typed “{value}”, then the keyboard moved to another field (exit {moved.returncode}): the server "
           f"still holds “{held()}” after {REFUSAL_WAIT:g} s")
    app.ax("focus", field, check=False)
    app.ax("action", field, "AXConfirm")
    t.wait(f"the server to hold {what}'s “{value}” after Return", lambda: held() == value, 30)
    t.note(f"{what}: Return (AXConfirm) saved “{value}” on the server")


@row("K12", "Leaving a field without Return sends and saves nothing", unlocked=True)
def k12(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    knock_name = f"Knock here {secrets.token_hex(2)}"
    knock_room = bob.call("POST", "/_matrix/client/v3/createRoom", {
        "name": knock_name, "preset": "private_chat", "visibility": "public", "room_version": "10",
        "initial_state": [{"type": "m.room.join_rules", "state_key": "", "content": {"join_rule": "knock"}}]})["room_id"]
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    parts = Parts(t)

    def ask_to_join() -> None:
        app.menu("File/Browse Public Rooms…")
        app.wait_for("the directory sheet", 30, label="Browse Public Rooms")
        row_node = t.wait(f"the directory's row of “{knock_name}”", lambda: next(
            (n for n in app.tree() if n["role"] in ("AXRow", "AXCell", "AXGroup")
             and (n.get("description") or n.get("title") or "").startswith(knock_name)), None), 30)
        ask = t.wait("its Ask to Join", lambda: next(
            (n for n in app.tree() if n["path"].startswith(row_node["path"] + "/") and n["role"] == "AXButton"
             and "Ask to Join" in (n.get("title"), n.get("description"))), None), 15)
        app.press(f"path={ask['path']}")
        box = t.wait("the Ask to Join message field", lambda: next(
            (n for n in app.tree() if n["role"] in ("AXTextArea", "AXTextField")
             and "Add a message" in " ".join(str(n.get(k) or "") for k in ("title", "description", "placeholder"))),
            None), 15)
        field = f"path={box['path']}"
        message = f"please let me in {secrets.token_hex(2)}"
        app.ax("focus", field, check=False)
        app.set(field, message)
        search = app.find(role="AXTextField")
        moved = app.ax("focus", f"path={search['path']}" if search else "role=AXButton;exact=Send Request", check=False)

        def knocked() -> Optional[str]:
            return bob.membership(knock_room, alice.user_id) == "knock" and "alice's knock is on the server" or None

        until = time.monotonic() + REFUSAL_WAIT
        while time.monotonic() < until:
            if knocked():
                raise Fail("leaving the Ask to Join message field without Send Request knocked on the room: the room's "
                           "moderators would see a request alice never sent")
            time.sleep(0.25)
        t.note(f"Ask to Join: “{message}” typed, the keyboard moved out of the field (exit {moved.returncode}): no "
               f"knock on the server after {REFUSAL_WAIT:g} s")
        if app.find(role="AXButton", exact="Send Request"):
            app.press("role=AXButton;exact=Send Request")
            t.wait("alice's knock after Send Request was pressed", knocked, 30)
            t.note("Send Request pressed through Accessibility: the server holds alice's knock")

    def name_and_status() -> None:
        # bob reads alice's status as the other person who would see it, so he shares a room with her, as in B19 (the
        # knock room is not one: alice only knocked). Made over the API before Settings opens; the window lists it.
        shared = bob.create_room(f"Shared {secrets.token_hex(2)}", invite=[alice.user_id])
        alice.join(shared)
        t.note(f"bob reads alice's status from a room they share ({status_msg(bob, alice)!r} before any field was "
               f"touched)")
        b20.open_account_information(t, app, alice)
        left_unsaved(t, app, b20.NAME, "role=AXTextField;label=Status", f"Alice {secrets.token_hex(2)}",
                     "the Name field", lambda: displayname(bob, alice))
        left_unsaved(t, app, "role=AXTextField;label=Status", b20.NAME, f"Away {secrets.token_hex(2)}",
                     "the Status field", lambda: status_msg(bob, alice))

    parts.run("Ask to Join", ask_to_join)
    parts.run("Name and Status", name_and_status)
    parts.end()


# MARK: B25


def open_details(t: Row, app: App, name: str, ready: Callable[[], Any], what: str) -> Any:
    """Opens the details of the open conversation `name` by pressing its name in the conversation header, as
    `rows_b12.show_details` does, but finds the header's button again for each press and presses it again when the window
    moved under the path between the read and the press (row B25, 2026-11-17: the header's path was read, then the
    window gained an element and the press met no element)."""
    last = [0.0]  # when a press last went through: the details take a moment to show, and a second press could close them

    def pressed() -> Any:
        found = ready()
        if found or time.monotonic() - last[0] < 5:
            return found
        tree = app.tree()
        header = next((n for n in tree if n["role"] == "AXGroup" and "Conversation header" in (n.get("title"),
                                                                                               n.get("description"))), None)
        button = header and next((n for n in tree if n["path"].startswith(header["path"] + "/")
                                  and n["role"] == "AXButton" and name in (n.get("title"), n.get("description"))), None)
        if button and app.ax("press", f"path={button['path']};role=AXButton", check=False).returncode == 0:
            last[0] = time.monotonic()
        return None
    try:
        t.wait(f"the details of “{name}” after pressing its name in the conversation header", pressed, 30, interval=1.0)
    except Fail as failure:
        tree = app.tree()
        header = kit.find_named(tree, "AXGroup", "Conversation header")
        buttons = [kit.name_of(n) for n in tree if n["role"] == "AXButton" and kit.name_of(n)]
        raise Fail(f"{failure}; the window {'has' if header else 'has no'} conversation header, and shows no {what}; "
                   f"its buttons: {buttons[-25:]}") from None
    return t.wait(what, ready, 30)


@row("B25", "A first click on a details row's label from another app joins nothing", unlocked=True)
def b25(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    name = f"Before {secrets.token_hex(2)}"
    old = bob.create_room(name, invite=[])
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(old)}/state/m.room.join_rules/", {"join_rule": "public"})
    version = bob.call("GET", "/_matrix/client/v3/capabilities")["capabilities"]["m.room_versions"]["default"]
    new = bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(old)}/upgrade", {"new_version": version})["replacement_room"]
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(new)}/state/m.room.name/", {"name": f"After {name}"})
    bob.invite(new, alice.user_id)
    alice.join(new)
    t.check(bob.membership(old, alice.user_id) != "join",
            f"bob upgraded “{name}” to {new}; alice joined only the new conversation")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    b12.open_conversation(t, app, f"After {name}")

    def join_label() -> Optional[Dict[str, Any]]:
        # The details' action row is one element to VoiceOver, a button named by its description with its inner text
        # hidden (DetailsCardView, `configureAccessibility`, `.action`): its label is clicked through it.
        return kit.find_named(app.tree(), "AXButton", "Join Earlier Conversation")

    open_details(t, app, f"After {name}", join_label, "the details' Join Earlier Conversation")

    def joined() -> Optional[str]:
        return bob.membership(old, alice.user_id) == "join" and "alice joined the earlier conversation" or None

    # Found again at the moment of the click: the window may gain an element after the details opened.
    label = t.wait("the details' Join Earlier Conversation", join_label, 30)
    query = f"path={label['path']}"
    refused(t, app, query, "the label “Join Earlier Conversation” in the details", joined)
    t.note(f"where that click went: {a16.what_the_click_met(app, query)}")
    t.note("the earlier conversation's members saw nothing: alice is not in it")
    # The same control pressed through Accessibility, as the person's second click: it joins, so the first click was
    # aimed at it. Found again for the press.
    label = t.wait("the details' Join Earlier Conversation", join_label, 30)
    app.press(f"path={label['path']};role=AXButton")
    t.wait("alice in the earlier conversation after Join Earlier Conversation was pressed", joined, 60)
    t.note("Join Earlier Conversation pressed through Accessibility: the server shows alice joined the earlier "
           "conversation")
