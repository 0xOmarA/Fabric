"""E. Notifications. These rows run on the identity that holds notification permission, one run at a time, and take
every notification they caused off Notification Center when they end (kit.Row.clear_notifications).

What each row reads comes from outside the app: usernoted's own log lines (notify.SystemLog), Notification Center's
delivered list read by a process of the identifier (kit.Row.delivered), the Dock's Accessibility, the homeserver's API
and a matrix-nio peer.
"""

from __future__ import annotations

import secrets
import time
from datetime import datetime

import notify
import steps
from kit import NOTIFYING, Fail, Row, Skip, row


def setup(t: Row, launch_env=None):
    """A server with alice and bob, the app signed in as alice in the background, and the system log of the account."""
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    log = notify.SystemLog(t)
    app = t.launch(extra_env=launch_env)
    steps.sign_in(t, app, server, alice)
    log.account = notify.account_key(t)
    return server, alice, bob, app, log


def joined_room(t: Row, alice, bob, name: str, direct: bool = False) -> str:
    room = bob.create_room(name, invite=[alice.user_id], direct=direct)
    alice.join(room)
    return room


def quit_to_agent(t: Row, app) -> int:
    t.wait("the agent's launchd job to run", t.agent_pid, 30)
    took = app.quit(timeout=120)
    agent = t.wait("the agent launchd runs to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 60)
    t.note(f"the app quit {took:.1f} s after its Quit menu item; the agent (pid {agent}) holds the account store")
    return agent


def notified(t: Row, log: notify.SystemLog, send, what: str, timeout: float = 15, category: str = "message"):
    """Sends with `send()` and waits for one post of `category`; returns the post and the send time."""
    sent = time.time()
    send()
    post = log.wait_post(what, sent, timeout, category=category)[0]
    return post, sent


def not_notified(t: Row, log: notify.SystemLog, quiet, sentinel, what: str) -> None:
    """Sends `quiet()` and then `sentinel()`, which notifies: the sentinel's post arriving with no post before it shows
    the quiet message was not notified (the app handles a room's events in order, and the two are one room or one sync
    apart), without waiting out a fixed time."""
    sent = time.time()
    quiet()
    time.sleep(0.5)
    sentinel()
    posts = log.wait_post(f"the post of the message sent after {what}", sent, 15, category="message")
    time.sleep(2)
    posts = log.posts(sent, category="message")
    t.check(len(posts) == 1, f"{what}: no notification; the next message's was the only post ({len(posts)} posts: "
                             f"{[p.req.split('.', 3)[-1] for p in posts]})")


@row("E1", "App open: a banner for another room, none for the room in view", notifications=True, unlocked=True)
def e1(t: Row) -> None:
    idle = notify.idle_seconds()
    if idle < 120:
        raise Skip(f"the row brings the app to the front, and the Mac was used {idle:.0f} s ago; it runs after two "
                   f"minutes without input")
    server, alice, bob, app, log = setup(t, {"FABRIC_SUITE_INPUT": "attending"})
    tag = secrets.token_hex(2)
    shown = steps.open_room(t, app, alice, bob, f"In view {tag}")
    other = joined_room(t, alice, bob, f"Elsewhere {tag}")
    steps.wait_shows(t, app, f"Elsewhere {tag}")
    before = notify.raise_app(app.pid)
    t.cleanups.append(lambda: notify.give_back(before))
    t.wait("the app to be frontmost", lambda: notify.int_frontmost() == app.pid, 10)
    t.note(f"the app (pid {app.pid}) was brought to the front with “In view {tag}” open (frontmost before: pid {before}); "
           f"the run reads the person as at the Mac (FABRIC_SUITE_INPUT=attending), since no input event may be posted")
    elsewhere = f"for the other room {secrets.token_hex(3)}"
    post, sent = notified(t, log, lambda: bob.send_text(other, elsewhere), "a notification for the other room")
    t.check(post.present, log.describe(post, sent) + "; the message went to “Elsewhere”, not the room in view")
    texts = [n for n in t.delivered() if elsewhere in n["body"]]
    t.check(len(texts) == 1, f"Notification Center lists it once: “{texts[0]['title'] if texts else '-'}”: "
                             f"“{texts[0]['body'] if texts else '-'}”")
    in_view = f"for the room in view {secrets.token_hex(3)}"
    not_notified(t, log, lambda: bob.send_text(shown, in_view),
                 lambda: bob.send_text(other, f"sentinel {secrets.token_hex(3)}"), "a message to the room in view")
    notify.give_back(before)
    t.check(not [n for n in t.delivered() if in_view in n["body"]],
            "Notification Center lists nothing for the message to the room in view")


@row("E2", "App closed: the agent posts within seconds", notifications=True)
def e2(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    room = bob.create_room(f"Notify room {secrets.token_hex(2)}", invite=[alice.user_id])
    alice.join(room)
    t.wait("the agent's launchd job to run", t.agent_pid, 30)
    account = t.wait("the account's store", t.stores, 15)[0].parent.name
    took = app.quit(timeout=120)
    agent = t.wait("the agent launchd runs to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 60)
    t.note(f"the app quit {took:.1f} s after its Quit menu item; the agent (pid {agent}) holds the account store")
    watch = t.watch_log(f'process == "usernoted" AND eventMessage BEGINSWITH "Delivering <NotificationRecord app:\\"{NOTIFYING}\\""')
    text = f"while you were away {secrets.token_hex(3)}"
    sent = time.time()
    bob.send_text(room, text)
    ours = f'req:"fab1.{account}.'
    entry = t.wait("the system to deliver a message notification of this account",
                   lambda: watch.matching(lambda e: ours in e["eventMessage"] and 'category:"message"' in e["eventMessage"]),
                   15)[0]
    delay = datetime.strptime(entry["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z").timestamp() - sent
    t.check(delay < 5, f"Notification Center delivered a message notification of account {account[:8]}… "
                       f"{delay:.2f} s after bob's message, with the app closed (usernoted: "
                       f"{entry['eventMessage'][:150]}…)")


@row("E3", "Encrypted rooms notify with decrypted text, app open and closed", notifications=True)
def e3(t: Row) -> None:
    server, alice, bob, app, log = setup(t)
    device = t.wait("the app's device on the server", lambda: [d["device_id"] for d in alice.devices()
                                                                if d["device_id"] != alice.device_id], 20)[0]
    t.wait("the app's device keys on the server", lambda: steps.keys_uploaded(alice, device), 30)
    peer = notify.NioPeer(t, bob)
    room = peer.create_room(f"Secret room {secrets.token_hex(2)}", invite=[alice.user_id])
    alice.join(room)
    t.wait("the app to hold the encrypted room", lambda: alice.membership(room, alice.user_id) == "join", 10)
    for phase in ("app open", "app closed"):
        if phase == "app closed":
            quit_to_agent(t, app)
        text = f"decrypted for you {phase} {secrets.token_hex(3)}"
        post, sent = notified(t, log, lambda: peer.send_text(room, text), f"a notification of nio's encrypted message ({phase})", 30)
        stored = [e for e in bob.messages(room, 10) if e.get("type") in ("m.room.encrypted", "m.room.message")
                  and e.get("sender") == bob.user_id][0]
        t.check(stored["type"] == "m.room.encrypted",
                f"{phase}: the server holds nio's message only as {stored['type']} (event {stored['event_id']})")
        listed = [n for n in t.delivered() if n["identifier"] == post.req]
        t.check(len(listed) == 1 and text in listed[0]["body"],
                f"{phase}: {log.describe(post, sent)}; Notification Center lists it with the decrypted text "
                f"“{listed[0]['body'] if listed else '-'}”")


@row("E7", "Read elsewhere clears it here", notifications=True)
def e7(t: Row) -> None:
    server, alice, bob, app, log = setup(t)
    room = joined_room(t, alice, bob, f"Read elsewhere {secrets.token_hex(2)}")
    for phase in ("app open", "app closed"):
        if phase == "app closed":
            quit_to_agent(t, app)
        text = f"read me elsewhere {phase} {secrets.token_hex(3)}"
        holder = {}
        post, sent = notified(t, log, lambda: holder.setdefault("event", bob.send_text(room, text)), f"the notification ({phase})")
        t.wait(f"Notification Center to list it ({phase})", lambda: [n for n in t.delivered() if n["identifier"] == post.req], 10)
        read_at = time.time()
        alice.call("POST", f"/_matrix/client/v3/rooms/{notify.quote(room)}/receipt/m.read/{notify.quote(holder['event'])}", {})
        removal = t.wait(f"the system to remove the notification after the read on another device ({phase})",
                         lambda: [r for r in log.removals(read_at) if r.req == post.req], 15)[0]
        left = [n for n in t.delivered() if n["identifier"] == post.req]
        t.check(not left, f"{phase}: alice read the message through another device's receipt; usernoted removed the "
                          f"notification {removal.at - read_at:.2f} s later and Notification Center no longer lists it")


@row("E11", "Dock badge", notifications=True)
def e11(t: Row) -> None:
    server, alice, bob, app, log = setup(t)
    tag = secrets.token_hex(2)
    group = joined_room(t, alice, bob, f"Group {tag}")
    direct = joined_room(t, alice, bob, f"Direct {tag}", direct=True)
    alice.call("PUT", f"/_matrix/client/v3/user/{notify.quote(alice.user_id)}/account_data/m.direct",
               {bob.user_id: [direct]})
    badge = lambda: notify.dock_badge(t)  # noqa: E731
    t.wait("the Dock to show the app's tile", lambda: badge() is not None, 20)
    seen = []

    def expect(label: str, why: str) -> None:
        t.wait(f"the Dock badge to read “{label}” ({why})", lambda: badge() == label, 20)
        seen.append(f"“{label}” {why}")

    expect("", "with nothing unread")
    bob.send_text(group, f"group news {secrets.token_hex(2)}")
    expect("•", "after a group message")
    for index in range(2):
        bob.send_text(direct, f"direct {index} {secrets.token_hex(2)}")
    expect("2", "after two direct messages")
    mention = bob.call("PUT", f"/_matrix/client/v3/rooms/{notify.quote(group)}/send/m.room.message/{secrets.token_hex(8)}",
                       {"msgtype": "m.text", "body": f"{alice.localpart}: look", "m.mentions": {"user_ids": [alice.user_id]}})
    expect("3", "after a mention in the group")
    alice.call("PUT", f"/_matrix/client/v3/pushrules/global/override/{notify.quote(group)}",
               {"conditions": [{"kind": "event_match", "key": "room_id", "pattern": group}], "actions": []})
    expect("2", "after the group was muted on another device (a Matrix mute silences its mention too)")
    bob.send_text(group, f"muted chatter {secrets.token_hex(2)}")
    later = bob.send_text(direct, f"direct after the chatter {secrets.token_hex(2)}")
    expect("3", "after the muted group spoke and a third direct message came (the chatter adds nothing)")
    alice.call("POST", f"/_matrix/client/v3/rooms/{notify.quote(direct)}/receipt/m.read/{notify.quote(later)}", {})
    expect("", "after the direct chat was read on another device, the muted group's unread messages showing nothing")
    t.note("the Dock's tile of the row's app read, in turn: " + "; ".join(seen) + f" (mention {mention['event_id']})")
