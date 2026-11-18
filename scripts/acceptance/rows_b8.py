"""B8. Read receipts, the read marker, unread counts, mark as unread.

The row checks five things, each from outside the app, and reports every one of them before it fails:

1. the sidebar's unread count for a room matches the messages another user sent (alice's own count on the server is
   the independent side);
2. opening the room sends a receipt and moves the read marker (`m.read` or `m.read.private` and `m.fully_read` in
   alice's own sync and account data), and the sidebar's count drops; once nobody looks, a new message gets no
   receipt and the count stays, until someone looks again;
3. Conversation › Mark as Unread sets `m.marked_unread` on the server, and Mark as Read clears it with a receipt;
4. another user's receipt shows as "Seen by 1" in the message's More actions card;
5. reactions this Mac cannot decrypt at the end of a conversation draw no row and count nothing, so reading the
   conversation's last message clears its count in the sidebar (the owner's report R18).

Part 2 depends on the receipt gate (FabricRuntime/Receipts/ReceiptGate.swift): the app marks a row read only while it is
the active application, its window key and visible, the login session unlocked and the system-wide idle time under
120 s. The runner launches the app without activating it and may not activate it (that would take the owner's focus),
so the row starts the copy with a stand-in person (`attention="attended"`, `FABRIC_SUITE_ATTENTION`) whose facts the
gate reads in place of those, and switches it to idle and back through the in-app driver (`App.set_attention`).
"""

from __future__ import annotations

import json
import re
import secrets
import subprocess
import time
from typing import Any, Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row

# MARK: The server's view


def _sync_filter(user: matrix.User, room: str) -> str:
    """A filter of `user`'s that limits sync to `room`'s receipts, unread counts and newest event."""
    body = {"room": {"rooms": [room], "timeline": {"limit": 1}, "state": {"types": []},
                     "account_data": {"types": []}, "ephemeral": {"types": ["m.receipt"]}},
            "presence": {"types": []}, "account_data": {"types": []}}
    return user.call("POST", f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/filter", body)["filter_id"]


class RoomView:
    """One user's view of one room over a full sync limited to it (the runner's own device, never the app's)."""

    def __init__(self, user: matrix.User, room: str):
        self.user = user
        self.room = room
        self.filter = _sync_filter(user, room)

    def joined(self) -> Dict[str, Any]:
        answer = self.user.call("GET", f"/_matrix/client/v3/sync?timeout=0&full_state=false&filter={self.filter}")
        return answer.get("rooms", {}).get("join", {}).get(self.room, {})

    def receipts_of(self, reader: str) -> Dict[str, str]:
        """The events `reader` has a receipt at, by receipt type (`m.read`, `m.read.private`)."""
        found: Dict[str, str] = {}
        for event in self.joined().get("ephemeral", {}).get("events", []):
            if event.get("type") != "m.receipt":
                continue
            for event_id, kinds in event.get("content", {}).items():
                for kind, readers in kinds.items():
                    if reader in readers:
                        found[kind] = event_id
        return found

    def notification_count(self) -> Optional[int]:
        counts = self.joined().get("unread_notifications")
        return None if counts is None else counts.get("notification_count", 0)


def account_data(user: matrix.User, room: str, kind: str) -> Optional[Dict[str, Any]]:
    try:
        return user.call("GET", f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/rooms/{matrix.quote(room)}"
                                f"/account_data/{kind}")
    except matrix.MatrixError as error:
        if error.status == 404:
            return None
        raise


def marked_unread(user: matrix.User, room: str) -> Optional[bool]:
    content = account_data(user, room, "m.marked_unread")
    return None if content is None else bool(content.get("unread"))


def fully_read(user: matrix.User, room: str) -> Optional[str]:
    content = account_data(user, room, "m.fully_read")
    return None if content is None else content.get("event_id")


# MARK: The facts the receipt gate reads, from outside the app


def front_pid() -> Optional[int]:
    """The pid of the active application, as Launch Services reports it (read only)."""
    front = subprocess.run(["/usr/bin/lsappinfo", "front"], capture_output=True, text=True, timeout=10).stdout.strip()
    if not front:
        return None
    info = subprocess.run(["/usr/bin/lsappinfo", "info", "-only", "pid", front], capture_output=True, text=True,
                          timeout=10).stdout
    match = re.search(r"=\s*(\d+)", info)
    return int(match.group(1)) if match else None


def system_idle() -> Optional[float]:
    """Seconds since the last keyboard or pointer input in the session (IOHIDSystem's HIDIdleTime, read only)."""
    out = subprocess.run(["/usr/sbin/ioreg", "-c", "IOHIDSystem", "-d", "4", "-r", "-k", "HIDIdleTime"],
                         capture_output=True, text=True, timeout=10).stdout
    match = re.search(r'"HIDIdleTime"\s*=\s*(\d+)', out)
    return int(match.group(1)) / 1e9 if match else None


def gate_facts(app: kit.App) -> str:
    front = front_pid()
    idle = system_idle()
    active = "is" if front == app.pid else "is not"
    idle_text = f"{idle:.0f} s" if idle is not None else "unknown"
    return (f"the app {active} the active application (front pid {front}, app pid {app.pid}); system input idle "
            f"{idle_text}; screen {'locked' if kit.screen_locked() else 'unlocked'}")


# MARK: The window's view


def sidebar_labels(app: kit.App, name: str) -> List[str]:
    """The accessibility labels of the room list rows naming `name` ("name, 3 unread, preview")."""
    labels = []
    for node in app.tree():
        if node["role"] not in ("AXRow", "AXCell"):
            continue
        # The app wraps names and counts in Unicode isolates ("⁨3⁩ unread"); VoiceOver does not read them.
        text = (node.get("description") or node.get("title") or "").translate(ISOLATES)
        if text.startswith(name):
            labels.append(text)
    return labels


ISOLATES = {ord(c): None for c in "⁦⁧⁨⁩"}


def show_menu_on(app: kit.App, find: Any, text: str) -> subprocess.CompletedProcess:
    """Show Menu on the message cell `find()` returns, found just before the act and read again at the same place just
    after it: a transcript that reflowed in between puts another message there, whose card would answer for this one
    (a read receipt covers every earlier message, so an earlier one's card reads "Seen by 1" too: 2026-11-17), so the
    row fails rather than reading the wrong card."""
    found = find()
    if found is None:
        raise Fail(f"no transcript cell reads “{text}”")
    shown = app.ax("action", f"path={found['path']}", "AXShowMenu", check=False)
    there = next((n for n in app.tree() if n["path"] == found["path"]), None)
    if there is None or text not in (there.get("description", "") + there.get("title", "")):
        raise Fail(f"the transcript moved under Show Menu: the place of “{text}” now holds "
                   f"“{(there or {}).get('description', 'nothing')[:80]}”, so the card that opened may be another message's")
    return shown


def sidebar_says(app: kit.App, name: str, words: str) -> bool:
    return any(words in label for label in sidebar_labels(app, name))


def sidebar_unread(app: kit.App, name: str) -> bool:
    return any(re.search(r"\d+ unread|unread messages|marked unread|mentions", label)
               for label in sidebar_labels(app, name))


def menu_titles(app: kit.App, menu: str) -> List[str]:
    """The item titles of the menu bar's `menu` as Accessibility reads them (the driver lists them when an item is not
    found)."""
    result = app.ax("menu", f"{menu}/⁣no such item", check=False)
    match = re.search(r"found \[(.*)\]", result.stderr)
    return re.findall(r'"([^"]*)"', match.group(1)) if match else []


def toggle_read(app: kit.App, title: str) -> bool:
    """Chooses Conversation › `title` ("Mark as Read" or "Mark as Unread"); False when the menu holds the other one."""
    try:
        app.menu(f"Conversation/{title}")
        return True
    except Fail as failure:
        if "no menu item" in str(failure):
            return False
        raise


# MARK: The row


@row("B8", "Read receipts, read marker, unread counts, mark unread", unlocked=True)
def b8(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False, attention="attended")
    steps.sign_in(t, app, server, alice)
    failures: List[str] = []

    def part(name: str, body) -> None:
        try:
            body()
        except Fail as failure:
            failures.append(f"{name}: {failure}")
            dump = t.folder / f"tree-{len(failures)}.jsonl"
            dump.write_text("\n".join(json.dumps(node) for node in app.tree()) + "\n")
            t.note(f"PART FAILED, {name}: {failure} (the window's tree then: {dump.name}, kept with --keep)")

    # A room to show first, so the read room is not shown before alice opens it.
    other = f"Lobby {secrets.token_hex(2)}"
    other_room = bob.create_room(other, invite=[alice.user_id])
    alice.join(other_room)
    steps.wait_shows_anywhere(t, app, other)
    app.select(f"role=AXCell;label={other}")
    app.wait_for(f"the composer of “{other}”", 15, role="AXTextArea", label="Message")

    name = f"Read room {secrets.token_hex(2)}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    alice_view, bob_view = RoomView(alice, room), RoomView(bob, room)
    sent = [bob.send_text(room, f"note {index} {secrets.token_hex(3)}") for index in range(3)]
    newest = sent[-1]

    # 1. The count matches what bob sent.
    def count_matches() -> None:
        t.wait("the server to count 3 notifying messages for alice", lambda: alice_view.notification_count() == 3, 20)
        t.note(f"server: alice's notification_count in “{name}” is 3 after bob sent 3 messages")
        t.wait(f"the sidebar row of “{name}” to read “3 unread”", lambda: sidebar_says(app, name, "3 unread"), 30)
        t.note(f"sidebar: {sidebar_labels(app, name)}")
    part("unread count", count_matches)

    # 2. Opening the room sends a receipt, moves the read marker and drops the count.
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 15, role="AXTextArea", label="Message")
    t.note(f"opened “{name}”; {gate_facts(app)}")

    def receipt_on_open() -> None:
        try:
            kinds = t.wait("a receipt of alice at bob's newest message on the server",
                           lambda: {k: e for k, e in alice_view.receipts_of(alice.user_id).items() if e == newest}, 45)
        except Fail as failure:
            raise Fail(f"{failure}; alice's receipts {alice_view.receipts_of(alice.user_id)}, newest {newest}; "
                       f"{gate_facts(app)}") from None
        t.note(f"server: alice's {', '.join(sorted(kinds))} receipt is at {newest}"
               + (f"; bob sees {bob_view.receipts_of(alice.user_id)}" if "m.read" in kinds else ""))
        t.wait("alice's m.fully_read at bob's newest message", lambda: fully_read(alice, room) == newest, 15)
        t.note(f"server: alice's m.fully_read is at {newest}")
        t.wait("the server to count 0 for alice", lambda: alice_view.notification_count() == 0, 15)
        t.wait(f"the sidebar row of “{name}” to drop its unread count", lambda: not sidebar_unread(app, name), 20)
        t.note(f"server count 0; sidebar: {sidebar_labels(app, name)}")
    part("receipt and read marker on opening", receipt_on_open)

    # 2b. Nobody looking: a new message gets no receipt and stays counted; looking again receipts it.
    def nothing_while_idle() -> None:
        nonlocal newest
        app.set_attention("idle")
        later = bob.send_text(room, f"while away {secrets.token_hex(3)}")
        t.wait("the server to count 1 for alice after bob's message while idle",
               lambda: alice_view.notification_count() == 1, 20)
        t.wait(f"the sidebar row of “{name}” to read “1 unread”", lambda: sidebar_says(app, name, "1 unread"), 30)
        try:
            t.wait("a receipt of alice at bob's message sent while idle",
                   lambda: later in alice_view.receipts_of(alice.user_id).values(), 10)
        except Fail:
            t.note(f"idle: no receipt of alice at {later} for 10 s with it shown (receipts "
                   f"{alice_view.receipts_of(alice.user_id)}); server count 1; sidebar {sidebar_labels(app, name)}")
        else:
            raise Fail(f"alice's receipt reached {later} while nobody was looking; {gate_facts(app)}")
        app.set_attention("attended")
        t.wait("a receipt of alice at bob's message once someone looks again",
               lambda: later in alice_view.receipts_of(alice.user_id).values(), 20)
        t.wait("the server to count 0 for alice again", lambda: alice_view.notification_count() == 0, 15)
        t.note(f"attended again: alice's receipts {alice_view.receipts_of(alice.user_id)}, server count 0")
        newest = later
    part("nothing receipted while idle", nothing_while_idle)

    # 3. Mark as Read (when the room still reads unread), Mark as Unread, Mark as Read.
    def server_state() -> str:
        return (f"server then: alice's receipts {alice_view.receipts_of(alice.user_id)}, newest {newest}, "
                f"m.marked_unread {account_data(alice, room, 'm.marked_unread')}, count {alice_view.notification_count()}, "
                f"Conversation menu {[x for x in menu_titles(app, 'Conversation') if x.startswith('Mark as')]}")

    def mark_read_and_unread() -> None:
        t.note(f"before Mark as Read: {server_state()}")
        if toggle_read(app, "Mark as Read"):
            try:
                t.wait("a receipt of alice at bob's newest message after Mark as Read",
                       lambda: newest in alice_view.receipts_of(alice.user_id).values(), 20)
            except Fail as failure:
                # Known until suite-seams is in the shared app: a test copy is never frontmost, has no main window,
                # and drops menu commands without a fixed target (defect file b10.md).
                raise Fail(f"{failure}; {server_state()}; a test copy without a main window drops this command "
                           f"(b10.md, fix on suite-seams)") from None
            t.wait("the server to count 0 for alice after Mark as Read", lambda: alice_view.notification_count() == 0, 15)
            t.wait(f"the sidebar row of “{name}” to drop its count after Mark as Read",
                   lambda: not sidebar_unread(app, name), 20)
            t.note(f"Mark as Read: server receipts {alice_view.receipts_of(alice.user_id)}, count 0, "
                   f"sidebar {sidebar_labels(app, name)}")
        try:
            t.wait("Conversation › Mark as Unread to be offered", lambda: toggle_read(app, "Mark as Unread"), 15)
        except Fail as failure:
            raise Fail(f"{failure}; {server_state()}") from None
        t.wait("m.marked_unread {unread: true} for alice on the server", lambda: marked_unread(alice, room) is True, 15)
        t.wait(f"the sidebar row of “{name}” to read “marked unread”", lambda: sidebar_says(app, name, "marked unread"),
               20)
        t.note(f"Mark as Unread: server m.marked_unread {account_data(alice, room, 'm.marked_unread')}, "
               f"sidebar {sidebar_labels(app, name)}")
        t.wait("Conversation › Mark as Read to be offered again", lambda: toggle_read(app, "Mark as Read"), 15)
        t.wait("m.marked_unread {unread: false} for alice on the server", lambda: marked_unread(alice, room) is False, 15)
        t.note(f"Mark as Read again: server m.marked_unread {account_data(alice, room, 'm.marked_unread')}")
    part("mark as read and unread", mark_read_and_unread)

    # 4. Bob's receipt on alice's message shows as Seen by 1.
    def seen_by() -> None:
        text = f"read me {secrets.token_hex(3)}"
        mine = alice.send_text(room, text)
        steps.wait_shows_anywhere(t, app, text, timeout=20)
        # The message is a cell of the transcript's table; the sidebar's cell of the room quotes it as its preview.
        def message_cell() -> Optional[Dict[str, Any]]:
            return next((n for n in app.tree() if n["role"] == "AXCell" and text in n.get("description", "")
                         and not n.get("description", "").startswith(name)), None)

        def show_menu() -> subprocess.CompletedProcess:
            return show_menu_on(app, message_cell, text)

        cell = t.wait(f"a transcript cell reading “{text}”", message_cell, 20)
        actions = [a.split("\n")[0] for a in (cell or {}).get("actions", [])]
        shown = show_menu()
        if shown.returncode != 0:
            raise Fail(f"the message cell “{text}” refuses Show Menu ({shown.stderr.strip()}); its actions are "
                       f"{sorted(set(actions))}, none of which opens More actions or Seen by, so other people's "
                       f"receipts cannot be reached through Accessibility")
        try:
            t.wait("the More actions card to read “Not seen yet”", lambda: steps.shows_anywhere(app, "Not seen yet"), 15)
        except Fail as failure:
            raise Fail(f"{failure}: Show Menu on the message cell opened no card that Accessibility reads; its "
                       f"actions are {sorted(set(actions))}, none of which opens More actions or Seen by") from None
        t.note("before bob's receipt the card reads “Not seen yet”")
        bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(mine)}", {})
        t.wait("bob's m.read at alice's message on the server", lambda: bob_view.receipts_of(bob.user_id).get("m.read")
               == mine, 15)

        def reopened_says() -> bool:
            # The card reads its readers when it opens; a second card replaces the first (MenuCard.show).
            show_menu()
            return steps.shows_anywhere(app, "Seen by 1")
        t.wait("the More actions card to read “Seen by 1”", reopened_says, 30, interval=2)
        t.note(f"after bob's receipt at {mine} the card reads “Seen by 1”")
    part("other people's receipts", seen_by)

    # 5. A conversation whose newest events are reactions this Mac cannot decrypt (the owner's report R18): they draw no
    # row and count nothing, so the sidebar counts bob's message alone, and once the conversation is opened and read
    # alice's receipt reaches the message and the sidebar row drops its count. (Where the receipt goes past the hidden
    # reactions is the activity-lines field's work; the server's count is noted, not checked, until it lands.)
    def unreadable_reactions() -> None:
        plans = f"Plans {secrets.token_hex(2)}"
        plans_room = bob.create_room(plans, invite=[alice.user_id], encrypted=True)
        alice.join(plans_room)
        plans_view = RoomView(alice, plans_room)
        agenda = bob.send_text(plans_room, f"Offsite agenda {secrets.token_hex(3)}")
        reactions = [unreadable_reaction(bob, plans_room, agenda, key) for key in ("👍", "🎉")]
        t.wait("the server to count bob's message and both reactions for alice",
               lambda: plans_view.notification_count() == 3, 20)
        t.wait(f"the sidebar row of “{plans}” to read “1 unread”, the message alone",
               lambda: sidebar_says(app, plans, "1 unread"), 30)
        t.note(f"before opening: server count 3, sidebar {sidebar_labels(app, plans)}")
        app.select(f"role=AXCell;label={plans}")
        app.wait_for(f"the composer of “{plans}”", 15, role="AXTextArea", label="Message")
        try:
            t.wait("a receipt of alice at bob's message on the server",
                   lambda: agenda in plans_view.receipts_of(alice.user_id).values(), 45)
        except Fail as failure:
            raise Fail(f"{failure}; alice's receipts {plans_view.receipts_of(alice.user_id)}, message {agenda}, "
                       f"reactions {reactions}; {gate_facts(app)}") from None
        t.wait(f"the sidebar row of “{plans}” to drop its unread count", lambda: not sidebar_unread(app, plans), 20)
        t.note(f"read: receipts {plans_view.receipts_of(alice.user_id)}, server count {plans_view.notification_count()}, "
               f"sidebar {sidebar_labels(app, plans)}")
    part("reactions this Mac cannot decrypt at the end", unreadable_reactions)

    if failures:
        raise Fail(f"{len(failures)} of 6 parts failed: " + " | ".join(failures))


def unreadable_reaction(sender: matrix.User, room: str, target: str, key: str) -> str:
    """An `m.room.encrypted` reaction of `sender` to `target`, its relation in the clear as the specification keeps it,
    sealed with a Megolm session nobody shares: no device can decrypt it, as on a Mac whose key never came."""
    content = {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AwgAEnACc2Vzc2lvbiB1bmtub3du",
               "session_id": f"never-shared-{secrets.token_hex(4)}", "sender_key": "nTQ2mY4p0Pz2xgD5Yb3yHqG0b3Kk2w1yH1vYf3z9xQ0",
               "device_id": "BOBPHONE", "m.relates_to": {"rel_type": "m.annotation", "event_id": target, "key": key}}
    txn = secrets.token_hex(8)
    return sender.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.encrypted/{txn}", content)["event_id"]
