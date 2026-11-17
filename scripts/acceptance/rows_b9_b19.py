"""B9 typing notices both ways and B19 presence shown, set and switched off.

The independent side is a second user, bob, on the row's own tuwunel: he types and sets his presence over the
client-server API, and he long-polls `/sync` on a thread of the runner (`Feed`), which records every `m.typing` of the
room and every `m.presence` of the app's user with the moment it arrived. tuwunel holds a typing notice for about 30 s
whatever shorter timeout the client asks for (measured), so a stop that reaches bob well before that after the app was
typed in can only be the app's own stop request.
"""

from __future__ import annotations

import json
import re
import secrets
import threading
import time
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Row, row

# When tuwunel expires a typing notice by itself: measured 30 s after a start that asked for the app's 10 s (it raises
# a client's timeout to its `typing_client_timeout_min_s`), while an explicit stop reaches another user's sync at once.
SERVER_TYPING_FLOOR = 30.0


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

    def history(self, room: str, start: float) -> str:
        with self.lock:
            seen = [(round(when - start, 1), users) for when, room_id, users in self.typing if room_id == room]
        return f"typing seen {seen}, {len(self.errors)} sync errors {self.errors[-2:]}"


def typing_fresh(user: matrix.User, room: str) -> Optional[List[str]]:
    """Who the room's typing list holds now, from a fresh initial `/sync` of `user` (no since token)."""
    sync_filter = json.dumps({"room": {"rooms": [room], "timeline": {"limit": 1}, "state": {"types": []}}})
    answer = user.call("GET", f"/_matrix/client/v3/sync?timeout=0&set_presence=offline&filter={matrix.quote(sync_filter)}")
    for event in answer.get("rooms", {}).get("join", {}).get(room, {}).get("ephemeral", {}).get("events", []):
        if event.get("type") == "m.typing":
            return list(event.get("content", {}).get("user_ids", []))
    return None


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


def typing_texts(app: kit.App, anchor: str = "") -> List[str]:
    """The typing line's words ("bob is typing", "bob and carol are typing", "Several people are typing"). With
    `anchor`, the read must also show it (`steps.texts_with`), so an empty answer is a read of the conversation."""
    shown = steps.texts_with(app, anchor) if anchor else app.texts()
    return [text for text in shown if " is typing" in text or " are typing" in text]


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
    name = f"Notice room {secrets.token_hex(2)}"
    room = steps.open_room(t, app, alice, bob, name)
    feed = Feed(bob, [room])
    try:
        t.wait("bob's first sync", feed.ready, 30)
        b9_incoming(t, app, bob, room, name)
        b9_outgoing(t, app, alice, room, feed)
    finally:
        feed.stop()
    b9_draft_kept(t, app, alice, bob, name)


def b9_draft_kept(t: Row, app: kit.App, alice: matrix.User, bob: matrix.User, name: str) -> None:
    """Text set in the message box and another conversation chosen within a second, long before the 2 s draft save:
    back in the first conversation (`name`) the box holds the text, so the switch itself kept it. A list cell is named
    by its description ("<name>, <last activity>"), which changes with the draft, so the cell is found by the name."""
    composer = "role=AXTextArea;label=Message"
    other = f"Second room {secrets.token_hex(2)}"
    words = f"kept across a switch {secrets.token_hex(3)}"
    second = bob.create_room(other, invite=[alice.user_id])
    alice.join(second)
    t.wait(f"“{other}” in the conversation list", lambda: app.find(role="AXCell", label=other), 20)
    names = [label for n in app.tree() if n.get("role") == "AXCell"
             for label in (n.get("title") or n.get("description") or "",) if label.startswith(name)]
    t.check(bool(names), f"the list shows the first conversation “{name}” ({names})")
    app.set(composer, words)
    typed = time.monotonic()
    app.select(f"role=AXCell;label={other}")
    switched = time.monotonic() - typed
    t.check(switched < 1.0, f"the other conversation was chosen {switched:.2f} s after the text was set, inside the 2 s save")
    app.wait_for(f"the composer of “{other}”", 15, role="AXTextArea", label="Message")
    app.select(f"role=AXCell;label={name}")
    # The draft is read from the message box itself: the list's preview of the draft would show the same words.
    back = t.wait("the first conversation's message box to hold the text again",
                  lambda: (box := app.find(role="AXTextArea", label="Message")) is not None and box.get("value") == words, 15)
    t.check(bool(back), f"back in “{name}”, the message box holds “{words}”, typed {switched:.2f} s before the switch")
    app.set(composer, "")


def b9_incoming(t: Row, app: kit.App, bob: matrix.User, room: str, name: str) -> None:
    """bob types over the API: the line over the composer names him, and goes once he stops. Each read that finds no
    typing line also shows the open conversation's name, so it read the conversation."""
    before = typing_texts(app, name)
    t.check(not before, f"before bob types, the window shows “{name}” and no typing line ({before})")
    started = time.monotonic()
    set_typing(bob, room, True, timeout_ms=60000)
    shown = t.wait("the window to show that bob is typing",
                   lambda: [s for s in typing_texts(app) if "bob" in s.lower() and "is typing" in s.lower()], 20)
    t.note(f"bob's typing notice (60 s timeout) showed as “{shown[0]}” {time.monotonic() - started:.1f} s after "
           f"the server took it")
    stopped = time.monotonic()
    set_typing(bob, room, False)
    t.wait("the typing line to go after bob stopped", lambda: not typing_texts(app, name), 20)
    took = time.monotonic() - stopped
    t.check(took < 30, f"the typing line went {took:.1f} s after bob's stop, long before his 60 s timeout ran out")


def b9_outgoing(t: Row, app: kit.App, alice: matrix.User, room: str, feed: Feed) -> None:
    """Text set in the composer reaches bob's sync as alice typing, and the app's stop reaches him well before tuwunel
    would have expired the notice itself (~30 s): when alice clears the composer, the stop must arrive before the 5 s
    idle stop of her last keystroke could have fired; when she pauses with text left, the idle stop must arrive. Both
    cases run; the row fails after both with what each showed."""
    composer = "role=AXTextArea;label=Message"
    log = t.watch_log(f'processIdentifier == {app.pid} AND eventMessage CONTAINS[c] "typing"')

    def typing() -> bool:
        return alice.user_id in (feed.typing_now(room) or [])

    failures = []
    for case in ("clear", "pause"):
        typed = time.monotonic()
        app.set(composer, f"draft {case} {secrets.token_hex(2)}")
        t.wait(f"bob's sync to show alice typing ({case})", typing, 20)
        start_seen = time.monotonic() - typed
        cleared = 0.0
        if case == "clear":
            last_key = time.monotonic()
            app.set(composer, f"draft {case} more {secrets.token_hex(2)}")
            cleared = time.monotonic()
            app.set(composer, "")
            # The idle stop of the last keystroke cannot fire before last_key + TypingPolicy.idleLimit (5 s).
            latest = last_key + 5.0 - 0.5
        else:
            latest = typed + SERVER_TYPING_FLOOR - 5
        deadline = typed + SERVER_TYPING_FLOOR + 15
        while time.monotonic() < deadline and typing():
            time.sleep(0.2)
        stopped_at = time.monotonic()
        stopped = not typing()
        words = (f"{case}: bob's sync showed alice typing {start_seen:.1f} s after text was set in the composer, and "
                 + (f"not typing {stopped_at - typed:.1f} s after it" if stopped else
                    f"still typing {deadline - typed:g} s after it")
                 + (f" ({stopped_at - cleared:.1f} s after the composer was cleared)" if cleared and stopped else ""))
        if stopped and stopped_at <= latest:
            reason = ("before the idle stop of the last keystroke could fire, so it is the stop on clearing"
                      if case == "clear" else
                      f"well before tuwunel's own expiry (~{SERVER_TYPING_FLOOR:g} s), so it is the app's idle stop")
            t.note(f"{words}, {reason}")
        else:
            failures.append(f"{words}, later than {latest - typed:.1f} s ({feed.history(room, typed)}; a fresh sync "
                            f"of bob lists {typing_fresh(feed.user, room)})")
        time.sleep(4.5)  # the next start must not fall in TypingPolicy's 4 s spacing after this stop
    app.set(composer, "")
    lines = [e.get("eventMessage", "") for e in log.matching(lambda e: True)]
    bodies = [re.search(r"(\d+) bytes out", line) for line in lines if "setTyping" in line]
    t.note("the app's log shows setTyping requests with bodies of "
           + (", ".join(f"{m.group(1)} bytes" for m in bodies if m) or "none")
           + " ({\"typing\":true,\"timeout\":10000} is 31 bytes, {\"typing\":false} is 16)")
    t.check(not failures, "; ".join(failures) or "both stops reached bob's sync from the app")


# MARK: B19


@row("B19", "Presence shown, set, switched off", unlocked=True)
def b19(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    # A stand-in person at the Mac: alice is online, and her members list is read, whatever the owner does; the kit's
    # default stand-in is nobody there (away).
    app = t.launch(agent=False, attention="attended")
    steps.sign_in(t, app, server, alice)
    name = f"Presence room {secrets.token_hex(2)}"
    room = steps.open_room(t, app, alice, bob, name)
    # carol watches; bob's own long-poll would set his presence and mask what he sets over the API.
    carol = server.register("carol")
    bob.invite(room, carol.user_id)
    carol.join(room)
    feed = Feed(carol, [room])
    problems: List[str] = []
    try:
        t.wait("carol's first sync", feed.ready, 30)
        b19_others(t, app, bob, room, problems)
        b19_own(t, app, alice, bob, room, name, feed)
    finally:
        feed.stop()
    b19_presence_disabled(t, problems)
    t.check(not problems, "; ".join(problems) or "no problem left over")


def member_line(app: kit.App, name: str) -> Optional[str]:
    """The members list's row of `name`, as VoiceOver reads it ("bob, Online, In a meeting"). A member reads as the
    cell inside its table row (a row a person chooses reads as a cell); the table row itself carries no words, so a
    search of the rows alone never finds the member, whatever presence the row shows."""
    tree = app.tree()
    table = next((n["path"] for n in tree if n["role"] == "AXTable" and (n.get("description") or n.get("title")) == "Members"), None)
    for node in tree:
        if node["role"] in ("AXCell", "AXRow") and (table is None or node["path"].startswith(table + "/")):
            words = node.get("description") or node.get("title") or ""
            plain = words.replace("\u2068", "").replace("\u2069", "")
            if plain.lower().startswith(name.lower()) and "," in plain:
                return plain
    return None


def b19_others(t: Row, app: kit.App, bob: matrix.User, room: str, problems: List[str]) -> None:
    """bob sets himself online with a status over the API: the room's members list shows it; offline: it goes."""
    status = f"In a meeting {secrets.token_hex(2)}"
    set_presence(bob, "online", status)
    t.note(f"the server shows bob as {presence(bob, bob.user_id)}")
    app.press("role=AXButton;label=members")
    try:
        line = t.wait("the members list to show bob online", lambda: (lambda w: w if w and "Online" in w else None)(
            member_line(app, "bob")), 30)
    finally:
        dump(t, app, "details")
    t.note(f"the members list shows bob online: “{line}”")
    try:
        line = t.wait("bob's status in his members row",
                      lambda: (lambda w: w if w and status in w else None)(member_line(app, "bob")), 20)
        t.note(f"the members list reads “{line}”: bob's presence and his status")
    except kit.Fail:
        problem = (f"bob's status “{status}”, which the server holds, never reached his members row, which still reads "
                   f"“{member_line(app, 'bob')}” 20 s after it showed him online")
        t.note("PROBLEM: " + problem)
        problems.append(problem)
    set_presence(bob, "offline")
    gone = t.wait("the members list to show bob no longer online", lambda: (
        lambda w: w if w and "Online" not in w else None)(member_line(app, "bob")), 30)
    t.note(f"after bob went offline the members list reads “{gone}”")
    close_details(t, app)


def close_details(t: Row, app: kit.App) -> None:
    """Closes the Conversation Details sheet the members button opened: while it shows, the quit question queues behind
    it and Quit does nothing (see the defect file)."""
    tree = app.tree()
    sheet = next((n["path"] for n in tree if n["role"] == "AXSheet"), None)
    close = next((n["path"] for n in tree if sheet and n["path"].startswith(sheet + "/") and n["role"] == "AXButton"
                  and n.get("description", n.get("title")) == "Close"), None)
    if close is None:
        raise kit.Fail(f"the Conversation Details sheet has no Close button (sheet {sheet})")
    app.press(f"path={close}")
    t.wait("the Conversation Details sheet to close", lambda: not app.find(role="AXSheet"), 20)


def open_account_settings(t: Row, app: kit.App) -> None:
    name = kit.plist_value(app.row.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    try:
        sections = app.wait_for("the Settings window's list of sections", 20, role="AXList", label="Settings sections")
        # The account's row, found by what it reads (its Matrix ID, the only row with an @), never by its place.
        steps.select_settings_row(t, app, "@")
        tab = app.wait_for("the account's Account information tab", 20, label="Account information")
        if tab["role"] in ("AXRadioButton", "AXButton", "AXTab"):
            app.press(f"path={tab['path']}")
        t.wait("the account's form", lambda: app.find(label="Profile photo") or app.find(label="Online status")
               or app.find(label="Change Password"), 20)
    finally:
        dump(t, app, "settings")


def b19_own(t: Row, app: kit.App, alice: matrix.User, bob: matrix.User, room: str, name: str, feed: Feed) -> None:
    """The app's user is online on the server while it runs; a status set in Settings reaches the server; with
    Show when I'm online turned off the server shows her offline and carol's sync never sees her online again, also
    after a relaunch."""
    seen = t.wait("the server to show alice online", lambda: presence(bob, alice.user_id).get("presence") == "online"
                  and presence(bob, alice.user_id), 30)
    t.note(f"while the app runs the server shows alice as {seen}")
    open_account_settings(t, app)
    app.wait_for("the online status checkbox", 20, role="AXCheckBox", label="Show when I'm online")
    status = f"Writing tests {secrets.token_hex(2)}"
    field = "role=AXTextField;label=Status"
    app.ax("focus", field, check=False)
    app.set(field, status)
    # Only Return and Save save the Status field; losing the focus does not. Return, as a person presses it: AXConfirm,
    # which must succeed, and the focus stays in the field, so nothing else can have saved it.
    app.ax("action", field, "AXConfirm")
    shown_field = (app.find(role="AXTextField", label=status) or {}).get("value")
    t.note(f"the Status field reads “{shown_field}” after it was set and Return was pressed in it (AXConfirm); the focus "
           f"was not moved")
    shown = t.wait("the server to show alice's status", lambda: (
        lambda p: p if p.get("status_msg") == status else None)(presence(bob, alice.user_id)), 30)
    t.check(shown.get("presence") == "online", f"after the Status field was set the server shows alice as {shown}")
    t.wait("carol's sync to carry alice's status", lambda: [c for _, c in feed.presence_of(alice.user_id)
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
    steps.wait_transcript_shows(t, app, name, text, timeout=30)
    try:
        took = app.quit(60)
    finally:
        if app.alive():
            dump(t, app, "quit")
    t.note(f"the app quit {took:.1f} s after Quit")
    relaunched = t.launch(agent=False, attention="attended")
    t.wait("the relaunched app to sync (connected to the server)",
           lambda: t.connected(relaunched.pid, t.servers[0].port), 60)
    second = f"after relaunch {secrets.token_hex(3)}"
    bob.send_text(room, second)
    relaunched.wait_for(f"“{name}” in the relaunched app's list", 30, role="AXCell", label=name)
    relaunched.select(f"role=AXCell;label={name}")
    steps.wait_shows_anywhere(t, relaunched, second, timeout=30)
    online = [(round(when - after_off, 1), c) for when, c in feed.presence_of(alice.user_id, after_off)
              if c.get("presence") != "offline"]
    t.check(not online and presence(bob, alice.user_id).get("presence") == "offline",
            f"with Show when I'm online off, across more syncs and a relaunch, carol's sync saw no presence of alice "
            f"other than offline ({online or 'none'}) and the server still shows {presence(bob, alice.user_id)}")


# Presence switched off, in each server's own configuration: tuwunel's `[global]` keys, and a Synapse configuration
# file's top-level `presence` (YAML; JSON is YAML).
PRESENCE_OFF = {
    "tuwunel": ["allow_local_presence = false", "allow_outgoing_presence = false"],
    "synapse": ['presence: {"enabled": false}'],
}


def presence_disabled_server(t: Row) -> kit.Server:
    """A second server of the run's kind with presence switched off from its first start (`PRESENCE_OFF`)."""
    return t.server(extra_config=PRESENCE_OFF[t.instance.homeserver])


def b19_presence_disabled(t: Row, problems: List[str]) -> None:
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
    open_account_settings(t, app)
    shown = [n for n in app.tree() if "Show when I'm online" in (n.get("title", "") + n.get("description", ""))]
    dump(t, app, "presence-disabled-settings")
    what = "the checkbox “Show when I'm online”" if shown else "no online status control"
    words = f"on a server with presence switched off, Settings > Account information shows {what}"
    if shown:
        t.note("PROBLEM: " + words)
        problems.append(words)
    else:
        t.note(words)


def _safe(call: Any) -> Any:
    try:
        return call()
    except matrix.MatrixError as error:
        return f"refused: {error}"
