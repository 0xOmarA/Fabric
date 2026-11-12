"""B9 typing notices both ways and B19 presence shown, set and switched off.

The independent side is a second user, bob, on the row's own tuwunel: he types and sets his presence over the
client-server API, and he long-polls `/sync` on a thread of the runner (`Feed`), which records every `m.typing` of the
room and every `m.presence` of the app's user with the moment it arrived. tuwunel holds a typing notice for at least
`typing_client_timeout_min_s` (15 s by default) whatever timeout the client asks for, so a stop that reaches bob sooner
than that after the app was typed in can only be the app's own stop request.
"""

from __future__ import annotations

import json
import secrets
import subprocess
import threading
import time
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Row, row

# tuwunel's least typing timeout: a notice set by a client stays this long unless the client stops it.
SERVER_TYPING_FLOOR = 15.0


class Feed:
    """`user`'s `/sync` long-poll on a thread: every `m.typing` of the watched rooms as (arrival, user ids) and every
    `m.presence` as (arrival, sender, content), from the first sync on."""

    def __init__(self, user: matrix.User, rooms: List[str]):
        self.user = user
        self.rooms = rooms
        self.typing: List[Tuple[float, str, List[str]]] = []
        self.presence: List[Tuple[float, str, Dict[str, Any]]] = []
        self.errors: List[str] = []
        self.since: Optional[str] = None
        self.lock = threading.Lock()
        self.running = True
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _run(self) -> None:
        sync_filter = json.dumps({"room": {"rooms": self.rooms, "timeline": {"limit": 1}, "state": {"types": []}},
                                  "account_data": {"types": []}})
        while self.running:
            path = f"/_matrix/client/v3/sync?timeout=5000&set_presence=offline&filter={matrix.quote(sync_filter)}"
            if self.since:
                path += f"&since={matrix.quote(self.since)}"
            try:
                answer = matrix.request(self.user.base, "GET", path, self.user.token, timeout=30)
            except (matrix.MatrixError, OSError) as error:
                self.errors.append(str(error))
                time.sleep(0.5)
                continue
            now = time.monotonic()
            with self.lock:
                for room_id, room in answer.get("rooms", {}).get("join", {}).items():
                    for event in room.get("ephemeral", {}).get("events", []):
                        if event.get("type") == "m.typing":
                            self.typing.append((now, room_id, list(event.get("content", {}).get("user_ids", []))))
                for event in answer.get("presence", {}).get("events", []):
                    if event.get("type") == "m.presence":
                        self.presence.append((now, event.get("sender", ""), dict(event.get("content", {}))))
                self.since = answer.get("next_batch", self.since)

    def ready(self) -> bool:
        return self.since is not None

    def typing_now(self, room: str) -> Optional[List[str]]:
        """Who the room's latest `m.typing` lists, or None before any arrived."""
        with self.lock:
            found = [users for _, room_id, users in self.typing if room_id == room]
        return found[-1] if found else None

    def typing_since(self, room: str, start: float) -> List[Tuple[float, List[str]]]:
        with self.lock:
            return [(when, users) for when, room_id, users in self.typing if room_id == room and when >= start]

    def presence_of(self, user_id: str, start: float = 0.0) -> List[Tuple[float, Dict[str, Any]]]:
        with self.lock:
            return [(when, content) for when, sender, content in self.presence if sender == user_id and when >= start]

    def stop(self) -> None:
        self.running = False


def presence(viewer: matrix.User, user_id: str) -> Dict[str, Any]:
    """`user_id`'s presence as the server tells `viewer` (`GET /presence/{userId}/status`)."""
    return viewer.call("GET", f"/_matrix/client/v3/presence/{matrix.quote(user_id)}/status")


def set_presence(user: matrix.User, state: str, status: Optional[str] = None) -> None:
    body: Dict[str, Any] = {"presence": state}
    if status is not None:
        body["status_msg"] = status
    user.call("PUT", f"/_matrix/client/v3/presence/{matrix.quote(user.user_id)}/status", body)


def set_typing(user: matrix.User, room: str, typing: bool, timeout_ms: int = 30000) -> None:
    body: Dict[str, Any] = {"typing": typing}
    if typing:
        body["timeout"] = timeout_ms
    user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/typing/{matrix.quote(user.user_id)}", body)


def typing_texts(app: kit.App) -> List[str]:
    return [text for text in app.texts() if "typing" in text.lower()]


def dump(t: Row, app: kit.App, name: str) -> None:
    """Writes the window's tree into the row's folder (kept with `--keep`), for the evidence of a failure."""
    (t.folder / f"{name}.tree.jsonl").write_text("\n".join(json.dumps(n) for n in app.tree()) + "\n")


# MARK: B9


@row("B9", "Typing notices both ways", unlocked=True)
def b9(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    room = steps.open_room(t, app, alice, bob, f"Typing room {secrets.token_hex(2)}")
    feed = Feed(bob, [room])
    try:
        t.wait("bob's first sync", feed.ready, 30)
        b9_incoming(t, app, bob, room)
        b9_outgoing(t, app, alice, room, feed)
    finally:
        feed.stop()


def b9_incoming(t: Row, app: kit.App, bob: matrix.User, room: str) -> None:
    """bob types over the API: the line over the composer names him, and goes once he stops."""
    t.check(not typing_texts(app), f"before bob types, the window shows no typing line ({typing_texts(app)})")
    started = time.monotonic()
    set_typing(bob, room, True, timeout_ms=60000)
    shown = t.wait("the window to show that bob is typing",
                   lambda: [s for s in typing_texts(app) if "bob" in s.lower() and "is typing" in s.lower()], 20)
    t.note(f"bob's typing notice (60 s timeout) showed as “{shown[0]}” {time.monotonic() - started:.1f} s after "
           f"the server took it")
    stopped = time.monotonic()
    set_typing(bob, room, False)
    t.wait("the typing line to go after bob stopped", lambda: not typing_texts(app), 20)
    took = time.monotonic() - stopped
    t.check(took < 30, f"the typing line went {took:.1f} s after bob's stop, long before his 60 s timeout ran out")


def b9_outgoing(t: Row, app: kit.App, alice: matrix.User, room: str, feed: Feed) -> None:
    """Text set in the composer reaches bob's sync as alice typing; the app's stop reaches him well before tuwunel's
    least timeout would have cleared it, both when alice pauses with text left (the 5 s idle stop) and when she clears
    the composer (the stop at once)."""
    composer = "role=AXTextArea;label=Message"
    for case in ("pause", "clear"):
        typed = time.monotonic()
        app.set(composer, f"typing check {case} {secrets.token_hex(2)}")
        t.wait(f"bob's sync to show alice typing ({case})",
               lambda: alice.user_id in (feed.typing_now(room) or []), 20)
        start_seen = time.monotonic() - typed
        if case == "clear":
            app.set(composer, "")
        t.wait(f"bob's sync to show alice no longer typing ({case})",
               lambda: alice.user_id not in (feed.typing_now(room) or [alice.user_id]), 30)
        stop_seen = time.monotonic() - typed
        t.check(stop_seen < SERVER_TYPING_FLOOR - 1,
                f"{case}: bob's sync showed alice typing {start_seen:.1f} s after text was set in the composer and "
                f"not typing {stop_seen:.1f} s after it, before tuwunel's least {SERVER_TYPING_FLOOR:g} s timeout "
                f"could have cleared it, so the app sent the stop")
        # The next start must not fall in TypingPolicy's 4 s spacing after this stop.
        time.sleep(4.5)
    app.set(composer, "")


# MARK: B19


@row("B19", "Presence shown, set, switched off", unlocked=True)
def b19(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    name = f"Presence room {secrets.token_hex(2)}"
    room = steps.open_room(t, app, alice, bob, name)
    # carol watches; bob's own long-poll would set his presence and mask what he sets over the API.
    carol = server.register("carol")
    bob.invite(room, carol.user_id)
    carol.join(room)
    feed = Feed(carol, [room])
    try:
        t.wait("bob's first sync", feed.ready, 30)
        b19_others(t, app, bob, room)
        b19_own(t, app, alice, bob, room, name, feed)
    finally:
        feed.stop()
    b19_presence_disabled(t)


def member_line(app: kit.App, name: str) -> Optional[str]:
    """The members list's row of `name`, as VoiceOver reads it ("bob, Online, In a meeting")."""
    for node in app.tree():
        if node["role"] == "AXRow":
            words = node.get("description") or node.get("title") or ""
            if words.lower().startswith(name.lower() + ","):
                return words
    return None


def b19_others(t: Row, app: kit.App, bob: matrix.User, room: str) -> None:
    """bob sets himself online with a status over the API: the room's members list shows it; offline: it goes."""
    status = f"In a meeting {secrets.token_hex(2)}"
    set_presence(bob, "online", status)
    t.note(f"the server shows bob as {presence(bob, bob.user_id)}")
    app.menu("View/Show Details")
    line = t.wait("the members list to show bob online", lambda: (lambda w: w if w and "Online" in w else None)(
        member_line(app, "bob")), 30)
    t.check(status in line, f"the window's members list reads “{line}”: bob's presence and his status")
    set_presence(bob, "offline")
    gone = t.wait("the members list to show bob no longer online", lambda: (
        lambda w: w if w and "Online" not in w else None)(member_line(app, "bob")), 30)
    t.note(f"after bob went offline the members list reads “{gone}”")


def open_account_settings(t: Row, app: kit.App) -> None:
    name = kit.plist_value(app.row.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    app.wait_for("the Settings window", 20, label="Account information")
    app.press("label=Account information")
    app.wait_for("the online status checkbox", 20, role="AXCheckBox", label="Show when I'm online")


def b19_own(t: Row, app: kit.App, alice: matrix.User, bob: matrix.User, room: str, name: str, feed: Feed) -> None:
    """The app's user is online on the server while it runs; a status set in Settings reaches the server; with
    Show when I'm online turned off the server shows her offline and bob's sync never sees her online again, also
    after a relaunch."""
    seen = t.wait("the server to show alice online", lambda: presence(bob, alice.user_id).get("presence") == "online"
                  and presence(bob, alice.user_id), 30)
    t.note(f"while the app runs the server shows alice as {seen}")
    open_account_settings(t, app)
    status = f"Writing tests {secrets.token_hex(2)}"
    app.set("role=AXTextField;label=Status", status)
    app.ax("action", "role=AXTextField;label=Status", "AXConfirm", check=False)
    shown = t.wait("the server to show alice's status", lambda: (
        lambda p: p if p.get("status_msg") == status else None)(presence(bob, alice.user_id)), 30)
    t.check(shown.get("presence") == "online", f"after the Status field was set the server shows alice as {shown}")
    t.wait("bob's sync to carry alice's status", lambda: [c for _, c in feed.presence_of(alice.user_id)
                                                          if c.get("status_msg") == status], 30)
    switched = time.monotonic()
    app.press("role=AXCheckBox;label=Show when I'm online")
    off = t.wait("the server to show alice offline", lambda: (
        lambda p: p if p.get("presence") == "offline" else None)(presence(bob, alice.user_id)), 30)
    t.note(f"{time.monotonic() - switched:.1f} s after Show when I'm online was turned off the server shows alice as "
           f"{off}")
    after_off = time.monotonic()
    # The app keeps syncing: bob's message reaching the open conversation proves at least one more /sync.
    text = f"still here {secrets.token_hex(3)}"
    bob.send_text(room, text)
    t.wait("the app's own sync to take bob's message", lambda: [m for m in alice.texts(room) if m["body"] == text], 10)
    app.quit(30)
    relaunched = t.launch(agent=False)
    t.wait("the relaunched app to sync (connected to the server)",
           lambda: t.connected(relaunched.pid, t.servers[0].port), 60)
    second = f"after relaunch {secrets.token_hex(3)}"
    bob.send_text(room, second)
    relaunched.wait_for(f"“{name}” in the relaunched app's list", 30, role="AXCell", label=name)
    relaunched.select(f"role=AXCell;label={name}")
    steps.wait_shows(t, relaunched, second, timeout=30)
    online = [(round(when - after_off, 1), c) for when, c in feed.presence_of(alice.user_id, after_off)
              if c.get("presence") != "offline"]
    t.check(not online and presence(bob, alice.user_id).get("presence") == "offline",
            f"with Show when I'm online off, across more syncs and a relaunch, bob's sync saw no presence of alice "
            f"other than offline ({online or 'none'}) and the server still shows {presence(bob, alice.user_id)}")


def presence_disabled_server(t: Row) -> kit.Server:
    """A second tuwunel of the row's, with local presence switched off (`allow_local_presence = false`)."""
    server = t.server()
    server.stop()
    config = server.folder / "tuwunel.toml"
    config.write_text(config.read_text() + "allow_local_presence = false\n")
    log = open(server.folder / "tuwunel.log", "a")
    server.process = subprocess.Popen([str(kit.TUWUNEL), "-c", str(config)], stdout=log, stderr=subprocess.STDOUT,
                                      stdin=subprocess.DEVNULL, start_new_session=True)
    matrix.wait_until_up(server.url, 30)
    return server


def b19_presence_disabled(t: Row) -> None:
    """On a server with presence switched off the app must not offer Show when I'm online, which it cannot honour."""
    for app in t.apps:
        if app.alive():
            app.quit(30)
    server = presence_disabled_server(t)
    dave, erin = server.register("dave"), server.register("erin")
    try:
        set_presence(erin, "online")
        answer = "accepted"
    except matrix.MatrixError as error:
        answer = f"refused: {error}"
    t.note(f"presence-disabled server: erin's PUT presence was {answer}; dave's GET of erin's presence: "
           f"{_safe(lambda: presence(dave, erin.user_id))}")
    t.new_root()
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, dave)
    name = kit.plist_value(app.row.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    app.wait_for("the Settings window", 20, label="Account information")
    app.press("label=Account information")
    t.wait("the account form to load", lambda: app.find(role="AXTextField", label="Name") or
           app.find(label="Matrix ID"), 20)
    shown = [n for n in app.tree() if "Show when I'm online" in (n.get("title", "") + n.get("description", ""))]
    dump(t, app, "presence-disabled-settings")
    what = "the checkbox “Show when I'm online”" if shown else "no online status control"
    t.check(not shown, f"on a server with presence switched off, Settings > Account information shows {what}")


def _safe(call: Any) -> Any:
    try:
        return call()
    except matrix.MatrixError as error:
        return f"refused: {error}"
