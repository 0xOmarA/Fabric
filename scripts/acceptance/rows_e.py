"""E. Notifications. These rows run on the identity that holds notification permission, one run at a time, and take
every notification they caused off Notification Center when they end (kit.Row.clear_notifications).

What each row reads comes from outside the app: usernoted's own log lines (notify.SystemLog), Notification Center's
delivered list read by a process of the identifier (kit.Row.delivered), the Dock's Accessibility, the homeserver's API
and a matrix-nio peer.
"""

from __future__ import annotations

import os
import re
import secrets
import time
from datetime import datetime

import notify
import steps
from kit import DEFAULT_ATTENTION, NOTIFYING, Fail, Row, Skip, row


def setup(t: Row, attention: str = DEFAULT_ATTENTION):
    """A server with alice and bob, the app signed in as alice in the background (with the stand-in person
    `attention`, `Row.launch`), and the system log of the account."""
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    log = notify.SystemLog(t)
    app = t.launch(attention=attention)
    steps.sign_in(t, app, server, alice)
    log.account = notify.account_key(t)
    return server, alice, bob, app, log


def joined_room(t: Row, alice, bob, name: str, direct: bool = False, app=None) -> str:
    """Bob's room `name` with alice joined over the API. With `app`, waits until the window lists it: the app has then
    synced past the join, so a message sent next arrives live, not as history of the app's first sync (which, rightly,
    notifies nothing; under load the first sync can end after the row sent its first message)."""
    room = bob.create_room(name, invite=[alice.user_id], direct=direct)
    alice.join(room)
    if app is not None:
        steps.wait_shows_anywhere(t, app, name, timeout=45)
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
    server, alice, bob, app, log = setup(t, attention="attended")
    tag = secrets.token_hex(2)
    shown = steps.open_room(t, app, alice, bob, f"In view {tag}")
    other = joined_room(t, alice, bob, f"Elsewhere {tag}")
    steps.wait_shows_anywhere(t, app, f"Elsewhere {tag}")
    before = notify.raise_app(app.pid)
    t.cleanups.append(lambda: notify.give_back(before))
    t.wait("the app to be frontmost", lambda: notify.int_frontmost() == app.pid, 10)
    t.note(f"the app (pid {app.pid}) was brought to the front with “In view {tag}” open (frontmost before: pid {before}); "
           f"the run reads the person as looking at the window (attention attended), since no input event may be "
           f"posted")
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


@row("E2", "App closed: the agent posts within seconds", notifications=True, unlocked=True)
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


@row("E3", "Encrypted rooms notify with decrypted text, app open and closed", notifications=True, unlocked=True)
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


@row("E7", "Read elsewhere clears it here", notifications=True, unlocked=True)
def e7(t: Row) -> None:
    server, alice, bob, app, log = setup(t)
    room = joined_room(t, alice, bob, f"Read elsewhere {secrets.token_hex(2)}", app=app)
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


@row("E11", "Dock badge", notifications=True, unlocked=True)
def e11(t: Row) -> None:
    server, alice, bob, app, log = setup(t)
    tag = secrets.token_hex(2)
    group = joined_room(t, alice, bob, f"Group {tag}", app=app)
    direct = joined_room(t, alice, bob, f"Direct {tag}", direct=True, app=app)
    alice.call("PUT", f"/_matrix/client/v3/user/{notify.quote(alice.user_id)}/account_data/m.direct",
               {bob.user_id: [direct]})
    badge = lambda: notify.dock_badge(t)  # noqa: E731
    steps.raise_for_dock(t, app.pid)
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


class Via:
    """The address the app signs in to, when it is not the server's own (a relay in front of it)."""

    def __init__(self, url: str):
        self.url = url


@row("E8", "No gap and no duplicate across launch, quit, kill -9, network loss, and a freeze standing in for sleep",
     notifications=True, unlocked=True)
def e8(t: Row) -> None:
    import signal
    import threading

    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    link = notify.CuttableLink(t, server, t.instance.port_base + 5)
    log = notify.SystemLog(t)
    app = t.launch()
    steps.sign_in(t, app, Via(link.url), alice)
    log.account = notify.account_key(t)
    t.wait("the agent's launchd job to run", t.agent_pid, 30)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    tag = secrets.token_hex(2)
    phases = ["app runs", "across quit", "agent alone", "across launch", "kill -9 of the app", "kill -9 of the agent",
              "network loss", "freeze and resume"]
    rooms = {phase: joined_room(t, alice, bob, f"{phase} {tag}", app=app) for phase in phases}
    sent = []

    def say(phase: str) -> str:
        body = f"{phase} #{sum(1 for p, _ in sent if p == phase) + 1} {secrets.token_hex(3)}"
        bob.send_text(rooms[phase], body)
        sent.append((phase, body))
        return body

    def posted(count: int, what: str, timeout: float = 30) -> None:
        log.wait_post(what, 0, timeout, category="message", count=count)

    def agent_owns() -> int:
        return t.wait("the agent to hold the account store",
                      lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 60)

    say("app runs"), say("app runs")
    posted(2, "the two posts while the app runs")

    say("across quit")
    quitting = threading.Thread(target=lambda: t.note(f"across quit: the app quit {app.quit(timeout=120):.1f} s after Quit"))
    quitting.start()
    time.sleep(0.3)
    say("across quit")
    quitting.join()
    agent = agent_owns()
    say("across quit")
    posted(5, "the posts across the quit")

    say("agent alone")
    posted(6, "the post while the agent runs alone")

    second = t.launch()
    say("across launch")
    t.wait("the relaunched app to hold the account store", lambda: set(t.store_writers()) == {second.pid}, 60)
    say("across launch")
    posted(8, "the posts across the launch")

    say("kill -9 of the app")
    posted(9, "the post before the kill")
    second.kill()
    say("kill -9 of the app")
    agent = agent_owns()
    say("kill -9 of the app")
    posted(11, "the posts after the app was killed", 60)
    t.note(f"kill -9 of the app: the agent (pid {agent}) took the account store over from the killed app (pid {second.pid})")

    t.signal(agent, signal.SIGKILL)
    killed = time.monotonic()
    say("kill -9 of the agent"), say("kill -9 of the agent")
    restarted = t.wait("launchd to restart the killed agent and it to hold the store",
                       lambda: (lambda p: p if p and p != agent and set(t.store_writers()) == {p} else None)(t.agent_pid()), 60)
    t.note(f"kill -9 of the agent: launchd restarted it (pid {agent} -> {restarted}) {time.monotonic() - killed:.1f} s later")
    posted(13, "the posts of the messages sent while the agent was dead", 60)
    agent = restarted

    t.wait("the agent to talk to the server through the relay", lambda: t.connected(agent, link.port), 30)
    link.cut()
    t.wait("the agent to lose its connection", lambda: not t.connected(agent, link.port), 30)
    say("network loss"), say("network loss")
    time.sleep(5)
    before = len(log.posts(category="message"))
    t.check(before == 13, f"network loss: nothing posted while the server could not be reached ({before - 13} posts)")
    link.restore()
    restored = time.monotonic()
    posted(15, "the posts after the network came back", 180)
    t.note(f"network loss: the two messages sent while the server was unreachable were posted "
           f"{time.monotonic() - restored:.1f} s after the network came back")

    t.signal(agent, signal.SIGSTOP)
    frozen = time.monotonic()
    try:
        say("freeze and resume")
        time.sleep(30)
    finally:
        t.signal(agent, signal.SIGCONT)
    posted(16, "the post after the agent resumed", 120)
    t.note(f"freeze and resume: the agent was stopped (SIGSTOP) {time.monotonic() - frozen:.0f} s with a message "
           f"arriving meanwhile, and posted it once resumed")

    time.sleep(5)
    posts = log.posts(category="message")
    listed = t.delivered()
    problems = []
    for phase, body in sent:
        entries = [n for n in listed if body in n["body"]]
        if len(entries) != 1:
            problems.append(f"“{body}” is listed {len(entries)} times")
            continue
        deliveries = [p for p in posts if p.req == entries[0]["identifier"]]
        if len(deliveries) != 1:
            problems.append(f"“{body}” was delivered {len(deliveries)} times")
    strays = [p.req for p in posts if not any(p.req == n["identifier"] for n in listed if any(b in n["body"] for _, b in sent))]
    if strays:
        problems.append(f"posts for no message sent: {strays}")
    t.check(not problems and len(posts) == len(sent),
            f"{len(sent)} messages across {len(phases)} phases ({', '.join(phases)}): each delivered exactly once "
            f"and listed once in Notification Center ({len(posts)} deliveries in usernoted's log)"
            + (f"; problems: {'; '.join(problems)}" if problems else ""))
    t.note("not exercised: a real system sleep and wake (it would put the owner's Mac to sleep); a SIGSTOP freeze "
           "stands in for the process side of it, but not for the system's sleep and wake notifications or the clock "
           "that stops during sleep")


@row("E10", "The agent runs after login: the bundle's agent job loads, runs at load and comes back after a kill",
     notifications=True, unlocked=True)
def e10(t: Row) -> None:
    """On the instance's own launchd job, never Service Management (which would change the owner's own background-item
    record): the bundle's agent job file is valid and asks for the agent role at load, kept alive; the app loads it as
    the instance's job, launchd starts the bundle's own executable in the agent role at once, the agent delivers with
    the app closed, and launchd starts it again after a kill -9. The app's registration call itself is checked in-process
    against a stand-in (AgentRegistrarTests, LaunchAndRegistrationTests); the real Service Management path and a real
    log in are a supervised pass with the owner present."""
    import plistlib
    import signal

    plist = t.bundle / "Contents" / "Library" / "LaunchAgents" / f"{t.identity}.agent.plist"
    linted = t_run(["/usr/bin/plutil", "-lint", str(plist)]).strip()
    with open(plist, "rb") as handle:
        template = plistlib.load(handle)
    t.check(linted.endswith(": OK") and template.get("BundleProgram") == "Contents/MacOS/Fabric"
            and "--fabric-role=agent" in template.get("ProgramArguments", []) and template.get("RunAtLoad") is True
            and template.get("KeepAlive") is True and template.get("LimitLoadToSessionType") == "Aqua",
            f"the bundle's agent job file {plist.name} is valid ({linted.rsplit(' ', 1)[-1]}): BundleProgram "
            f"{template.get('BundleProgram')}, arguments {template.get('ProgramArguments')}, RunAtLoad "
            f"{template.get('RunAtLoad')}, KeepAlive {template.get('KeepAlive')}, session {template.get('LimitLoadToSessionType')}")
    server, alice, bob, app, log = setup(t)
    label = t.instance.label
    agent = t.wait(f"launchd to run the instance's job {label}", t.agent_pid, 60)
    texts = t_run(["/usr/sbin/lsof", "-a", "-p", str(agent), "-d", "txt", "-F", "n"]).splitlines()
    program = next((line[1:] for line in texts if line.startswith("n") and line.endswith("/Contents/MacOS/Fabric")), "")
    printed = t_run(["/bin/launchctl", "print", f"gui/{os.getuid()}/{label}"])
    t.check(program == str(t.bundle / "Contents" / "MacOS" / "Fabric") and "--fabric-role=agent" in printed,
            f"the app loaded the agent as the instance's launchd job {label}, and launchd started it at load (pid "
            f"{agent}) running the row's bundle {program} --fabric-role=agent")
    room = joined_room(t, alice, bob, f"Agent job {secrets.token_hex(2)}", app=app)
    took = app.quit(timeout=120)
    owner = t.wait("the agent to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 60)
    text = f"through the agent job {secrets.token_hex(3)}"
    post, sent = notified(t, log, lambda: bob.send_text(room, text), "a notification from the agent with the app closed")
    t.note(f"the app quit {took:.1f} s after Quit; {log.describe(post, sent)}")
    t.signal(owner, signal.SIGKILL)
    killed = time.monotonic()
    again = t.wait("launchd to start the agent again after kill -9",
                   lambda: (lambda p: p if p and p != owner else None)(t.agent_pid()), 40)
    t.note(f"after kill -9 launchd started the agent again (pid {owner} -> {again}) {time.monotonic() - killed:.1f} s "
           f"later, as KeepAlive in the bundle's job file asks")
    t.note("not exercised here: the registration through Service Management and a real log out and log in, which "
           "change the owner's own background-item record and end his session; a supervised pass with him present")


def kit_job(label: str):
    import kit
    return kit.job(label)


def t_run(command):
    import kit
    return kit.run(command, check=False).stdout


@row("E12", "Focus and Do Not Disturb: Fabric posts every notification once; macOS decides whether it shows",
     notifications=True, unlocked=True)
def e12(t: Row) -> None:
    server, alice, bob, app, log = setup(t)
    room = joined_room(t, alice, bob, f"Focus {secrets.token_hex(2)}", app=app)
    results = []
    for phase in ("app open", "app closed"):
        if phase == "app closed":
            quit_to_agent(t, app)
        text = f"under the current Focus {phase} {secrets.token_hex(3)}"
        post, sent = notified(t, log, lambda: bob.send_text(room, text), f"the post ({phase})")
        t.check(post.suppression is not None, f"{phase}: {log.describe(post, sent)}; Focus mode "
                                              f"{post.focus_mode or 'none'} active")
        results.append(post)
    time.sleep(10)
    again = [p for p in log.posts(category="message") if p.req in {r.req for r in results}]
    t.check(len(again) == 2, f"10 s later each was delivered once ({len(again)} deliveries of the two); the app reads no "
                             f"Focus state and never posts again when a Focus ends")
    t.note("not exercised: a Focus that silences Fabric, which needs the owner's Focus settings changed")


def send_event(user, room: str, event_type: str, content: dict) -> str:
    return user.call("PUT", f"/_matrix/client/v3/rooms/{notify.quote(room)}/send/{event_type}/{secrets.token_hex(8)}",
                     content)["event_id"]


def mention(user, room: str, target) -> str:
    return send_event(user, room, "m.room.message", {"msgtype": "m.text", "body": f"{target.localpart}: over to you "
                      f"{secrets.token_hex(2)}", "m.mentions": {"user_ids": [target.user_id]}})


@row("E6", "Mentions, keywords, direct chats, invitations, threads and calls follow the push rules; a muted room is "
           "silent; a rule edited in Settings takes effect", notifications=True, unlocked=True)
def e6(t: Row) -> None:
    owner_away(t)
    server, alice, bob, app, log = setup(t)
    before = notify.int_frontmost()
    t.cleanups.append(lambda: notify.give_back(before))
    carol = server.register("carol")
    tag = secrets.token_hex(2)
    group = bob.create_room(f"Group {tag}", invite=[alice.user_id, carol.user_id])
    alice.join(group), carol.join(group)
    direct = joined_room(t, alice, bob, f"Direct {tag}", direct=True, app=app)
    alice.call("PUT", f"/_matrix/client/v3/user/{notify.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [direct]})
    muted = bob.create_room(f"Muted {tag}", invite=[alice.user_id, carol.user_id])
    alice.join(muted), carol.join(muted)
    alice.call("PUT", f"/_matrix/client/v3/pushrules/global/override/{notify.quote(muted)}",
               {"conditions": [{"kind": "event_match", "key": "room_id", "pattern": muted}], "actions": []})
    steps.wait_shows_anywhere(t, app, f"Group {tag}", timeout=45)
    steps.wait_shows_anywhere(t, app, f"Muted {tag}", timeout=45)
    seen = []

    def posts(what, send, category="message"):
        post, sent = notified(t, log, send, what, 20, category)
        seen.append(f"{what}: {post.category} {post.at - sent:.2f} s")
        return post

    root = {}
    posts("a group message", lambda: root.setdefault("id", bob.send_text(group, f"group {secrets.token_hex(2)}")))
    posts("a thread reply", lambda: send_event(bob, group, "m.room.message", {
        "msgtype": "m.text", "body": f"in the thread {secrets.token_hex(2)}",
        "m.relates_to": {"rel_type": "m.thread", "event_id": root["id"], "is_falling_back": True,
                         "m.in_reply_to": {"event_id": root["id"]}}}))
    posts("a direct message", lambda: bob.send_text(direct, f"direct {secrets.token_hex(2)}"))
    posts("an invitation", lambda: bob.create_room(f"Invite {tag}", invite=[alice.user_id]), category="invite")
    call = f"call-{secrets.token_hex(3)}"
    posts("a call", lambda: send_event(bob, direct, "m.call.invite", {
        "call_id": call, "lifetime": 60000, "version": "1", "party_id": "bob-party",
        "offer": {"type": "offer", "sdp": "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"}}),
          category="ring")
    send_event(bob, direct, "m.call.hangup", {"call_id": call, "version": "1", "party_id": "bob-party", "reason": "user_hangup"})
    not_notified(t, log, lambda: bob.send_text(muted, f"muted {secrets.token_hex(2)}"),
                 lambda: bob.send_text(direct, f"after the muted room {secrets.token_hex(2)}"), "a message in the muted room")
    not_notified(t, log, lambda: mention(bob, muted, alice),
                 lambda: bob.send_text(direct, f"after the muted mention {secrets.token_hex(2)}"),
                 "a mention in the muted room")

    keyword = f"pineapple{secrets.token_hex(2)}"
    app.menu("Fabric/Settings…")
    # Settings opens on the pane chosen last, which the identity's user defaults keep across rows and runs
    # (FabricSettingsRow): choose Notifications in the sidebar, as K6S does.
    app.wait_for("the Settings sidebar's Notifications row", 20, role="AXCell", exact="Notifications")
    app.press("role=AXCell;exact=Notifications")
    # “Mentions and keywords only” is a radio of the form kit's choice group, which Accessibility gives as
    # AXRadioButton (it was an NSButton read as AXCheckBox before the forms moved onto components; the lander's probe on
    # develop 836bfe35f6, 1128-050404-0e28): the choice is found by its words under either role.
    import kit
    choice = t.wait("the Notifications settings' choice “Mentions and keywords only”", lambda: next(
        (n for n in app.tree() if n["role"] in ("AXRadioButton", "AXCheckBox")
         and kit.name_of(n) == "Mentions and keywords only"), None), 15)
    app.press(f"path={choice['path']}")
    # The keywords area is a SwiftUI text field: a value set from outside never reaches its binding, so the word is
    # typed through the field editor (`insert`) and Return's commit asked for with AXConfirm.
    app.ax("insert", "role=AXTextField;exact=Keywords", keyword)
    app.ax("action", "role=AXTextField;exact=Keywords", "AXConfirm")
    rules = lambda: alice.call("GET", "/_matrix/client/v3/pushrules/global/")  # noqa: E731
    quiet = lambda rule: not rule.get("enabled", True) or "notify" not in rule.get("actions", [])  # noqa: E731
    t.wait("the server's rules to say group messages no longer notify (Fabric disables .m.rule.message)",
           lambda: quiet(next((r for r in rules()["underride"] if r["rule_id"] == ".m.rule.message"), {})), 20)
    content = t.wait(f"the server's rules to hold the keyword {keyword}",
                     lambda: [r for r in rules().get("content", []) if r.get("pattern") == keyword and "notify" in r["actions"]], 20)
    notify.give_back(before)
    t.note(f"Settings › Notifications: “Mentions and keywords only” and the keyword “{keyword}” set through the window; "
           f"the server's .m.rule.message no longer notifies (disabled) and content rule {content[0]['rule_id']} notifies")

    quit_to_agent(t, app)
    not_notified(t, log, lambda: bob.send_text(group, f"plain group {secrets.token_hex(2)}"),
                 lambda: mention(bob, group, alice), "a plain group message after the edit, with the app closed")
    seen.append("a mention in the group (the sentinel above): notified")
    posts("a keyword in the group, app closed", lambda: bob.send_text(group, f"who has the {keyword}?"))
    posts("a direct message, app closed", lambda: bob.send_text(direct, f"direct again {secrets.token_hex(2)}"))
    t.note("posted in turn: " + "; ".join(seen))


def banner_action(t: Row, text: str, *action: str) -> None:
    import kit
    deadline = time.monotonic() + 6
    while True:
        result = kit.run([str(kit.AXDRIVE), "banner", text, *action], check=False, timeout=30)
        if result.returncode == 0:
            t.note(f"Notification Center's banner showing “{text}”: {' '.join(action)} through Accessibility "
                   f"({result.stdout.strip()})")
            return
        if time.monotonic() > deadline:
            raise Fail(f"no banner action on “{text}”: {result.stderr.strip()[-400:]}")
        time.sleep(0.2)


def owner_away(t: Row) -> None:
    idle = notify.idle_seconds()
    if idle < 120:
        raise Skip(f"the row brings Fabric to the front (a notification click, the Settings window), and the Mac was "
                   f"used {idle:.0f} s ago; it runs after two minutes without input")


def interfaces(t: Row) -> list:
    """The app processes of the row's bundle (the test identity's fixed one), not its agent or a self-test."""
    import kit
    return [pid for pid in kit.processes_running(os.path.realpath(t.bundle) + "/")
            if "Contents/MacOS/Fabric" in t_run(["/bin/ps", "-o", "command=", "-p", str(pid)])
            and "--fabric-role=agent" not in t_run(["/bin/ps", "-o", "command=", "-p", str(pid)])
            and "--self-test" not in t_run(["/bin/ps", "-o", "command=", "-p", str(pid)])]


def launch_services_type(pid: int) -> str:
    """The type LaunchServices lists `pid` under as an application ("Foreground", "UIElement", "BackgroundOnly"), or ""
    when it lists no application for it (`lsappinfo`, read only)."""
    found = re.search(r'type="([^"]+)"', t_run(["/usr/bin/lsappinfo", "info", str(pid)]))
    return found.group(1) if found else ""


def windows_on_screen(pid: int) -> int:
    """How many on-screen windows `pid` owns (`axdrive onscreen`)."""
    import kit
    answer = t_run([str(kit.AXDRIVE), "onscreen", str(pid)]).strip()
    return int(answer) if answer.isdigit() else 0


def background_unlisted(t: Row, interface, agent: int) -> None:
    """E4's third point: the background part is no application, for LaunchServices and in the Dock's tree.

    - While the interface the click started runs, LaunchServices lists no application for the background part.
    - The interface quits; with the background part running on alone, LaunchServices still lists none for it.
    - The Dock, with the background part's job loaded by another process than the interface, as Service Management
      loads the shipping app's (the runner's job, every row's): within 10 s of the interface's Quit, with that agent
      running on, the Dock's tree holds no item of the bundle.
    - Evidence only, never a condition (the lead's decision of 2026-11-13, `.build/acceptance-defects/
      e4-requirement-agent-no-application.md`; the frame helper's of 2026-11-28, DECISIONS.md "Frame E4 point 3"): the
      runner's job is stopped and the copy is launched to load its own with `launchctl` from its own process
      (`Row.launch(own_agent_job=True)`), a path only a test copy takes; it runs 10 s and quits, and the Dock is read for
      10 s with that agent running on. A job loaded by the interface's own process is tied to it, and the Dock kept the
      tile for as long as that agent ran (2026-11-13: kept 10 s of 10, 4 of 4; 2026-11-28: 1128-065908-7933). The job
      is then stopped at once, well before macOS records a copy whose agent outlives it by about 30 s as an app with
      background activity.

    Fails on the app as of 2026-11-13: LaunchServices lists the background part as BackgroundOnly, and with the copy's
    own agent job the Dock kept the bundle's tile "running" after Quit for as long as the agent ran (test copies with
    the shipping app's plist). It passes once the background part stops registering with
    LaunchServices and the tile goes at Quit, the change the helper who owns Quit is making."""
    import kit
    beside = launch_services_type(agent)
    took = interface.quit(timeout=120)
    quit_at = time.monotonic()
    runner_tile = True
    while runner_tile and time.monotonic() - quit_at < 10:
        time.sleep(1)
        runner_tile = notify.dock_badge(t) is not None
    t.wait("the background part to hold the account store alone", lambda: set(t.store_writers()) == {agent}, 60)
    alone = launch_services_type(agent)
    kit.bootout(t.instance.label)
    t.wait("the runner's agent job to be gone", lambda: kit.job(t.instance.label) is None and not t.agent_pid(), 30)
    own = t.launch(own_agent_job=True)
    tied = t.wait("the copy to load its own agent job and launchd to run it", t.agent_pid, 60)
    steps.raise_for_dock(t, own.pid)
    t.wait("the Dock to show the copy's tile", lambda: notify.dock_badge(t) is not None, 20)
    time.sleep(10)
    own.quit(timeout=120)
    quit_at = time.monotonic()
    tile = True
    while tile and time.monotonic() - quit_at < 10:
        time.sleep(1)
        tile = notify.dock_badge(t) is not None
    tied_type = launch_services_type(tied)
    tied_runs = t.agent_pid() == tied
    kit.bootout(t.instance.label)
    stopped = time.monotonic() - quit_at
    t.note(f"point 3, evidence only (a job the copy's own process loaded, a path only test copies take): with that job "
           f"(pid {tied}, {'running' if tied_runs else 'gone'}) the Dock's tree "
           f"{'still held an item of the bundle 10 s after Quit' if tile else 'held no item of the bundle after Quit'}"
           f" (job stopped {stopped:.0f} s after the quit)")
    t.check(not beside and not alone and not tied_type and not runner_tile,
            f"point 3: LaunchServices lists the background part (pid {agent}) as “{beside or 'no application'}” beside "
            f"the interface and as “{alone or 'no application'}” alone after the interface quit {took:.1f} s after "
            f"Quit, and the copy's own job's agent (pid {tied}) as “{tied_type or 'no application'}”; with the runner's "
            f"job running on, the Dock's tree "
            f"{'still held an item of the bundle 10 s after Quit' if runner_tile else 'held no item of the bundle within 10 s of Quit'}"
            f"; expected: no application listed and no item")


@row("E4", "A click opens the room, also when only the agent runs: the click starts a new interface, which opens the "
           "room, and the agent stays no application", notifications=True, unlocked=True)
def e4(t: Row) -> None:
    """App open: a click on the banner opens the room. Agent only, three points: (1) the click starts the interface, a
    new process, not the background part coming forward; (2) the interface opens the conversation the notification
    was for; (3) the background part is still no application afterwards, for LaunchServices and in the Dock's tree
    (`background_unlisted`): point 3 holds only while the background part never registers with LaunchServices."""
    owner_away(t)
    server, alice, bob, app, log = setup(t)
    front = notify.int_frontmost()
    t.cleanups.append(lambda: notify.give_back(front))
    for phase in ("app open", "agent only"):
        name = f"Click {phase} {secrets.token_hex(2)}"
        room = joined_room(t, alice, bob, name, app=app)
        if phase == "agent only":
            agent = quit_to_agent(t, app)
            running = set(interfaces(t))
        text = f"click me {phase} {secrets.token_hex(3)}"
        post, sent = notified(t, log, lambda: bob.send_text(room, text), f"the notification ({phase})")
        t.check(post.banner, f"{phase}: {log.describe(post, sent)}")
        banner_action(t, text, "press")
        if phase == "agent only":
            # The new interface is the process that opens a window: macOS may also start the bundle for the click
            # itself, a process that a test copy ends at once (it has no data root of its own; the shipping app's
            # yields to the interface as an activator), so the first new process is not always the interface.
            pid = t.wait("the click to start an interface with a window",
                         lambda: next((p for p in interfaces(t) if p not in running and p != agent and windows_on_screen(p) > 0), None), 30)
            command = t_run(["/bin/ps", "-o", "command=", "-p", str(pid)]).strip()
            t.check(t.agent_pid() == agent and "--fabric-role=agent" not in command and windows_on_screen(agent) == 0,
                    f"point 1: the click started a new interface process (pid {pid}, not running before the click); "
                    f"the background part (pid {agent}) runs on as it was, with no window on screen")
            app = t.adopt(pid)
        app.wait_for(f"the window to open “{name}” ({phase})", 30, role="AXTextArea", label="Message")
        shown = t.wait(f"the window to show “{name}” and the message ({phase})",
                       lambda: steps.transcript_shows(app, name, text), 20)
        t.check(bool(shown), f"{'point 2: ' if phase == 'agent only' else ''}{phase}: the window shows “{name}”, the "
                             f"conversation the notification was for, with its composer and bob's message")
        notify.give_back(front)
        if phase == "agent only":
            background_unlisted(t, app, agent)


@row("E15", "Accepting an invitation banner opens and lists the joined channel", notifications=True, unlocked=True)
def e15(t: Row) -> None:
    owner_away(t)
    server, alice, bob, app, log = setup(t)
    joined_room(t, alice, bob, "Notification test lobby", app=app)
    for closed in (True, False):
        name = f"Project invite {secrets.token_hex(5)}"
        room = bob.create_room(name)
        if closed:
            quit_to_agent(t, app)
            running = set(interfaces(t))
        notified(t, log, lambda: bob.invite(room, alice.user_id), "the invitation banner", category="invite")
        banner_action(t, name, "action", "Accept")
        t.wait("the server to show joined membership", lambda: bob.membership(room, alice.user_id) == "join", 25)
        if closed:
            pid = t.wait("the notification to open a new interface window",
                         lambda: next((p for p in interfaces(t) if p not in running and windows_on_screen(p) > 0), None), 30)
            app = t.adopt(pid)
        steps.wait_open(t, app, name, 25)
        steps.wait_listed(t, app, name, 20)
        t.note(f"Accept opened “{name}” and listed it in Home with Fabric {'closed' if closed else 'open'} before the click")


@row("E16", "Message notification clicks land from cold launch, Activity, Preferences, a thread and offline",
     notifications=True, unlocked=True)
def e16(t: Row) -> None:
    from rows_activity_inbox import activity_tile, capture
    from rows_deep_message_links import flashing, send

    owner_away(t)
    server, alice, bob, app, log = setup(t)
    name, other_name = "Notification targets", "Different conversation"
    room = joined_room(t, alice, bob, name, app=app)
    joined_room(t, alice, bob, other_name, app=app)
    agent = quit_to_agent(t, app)
    running = set(interfaces(t))
    for surface in ("closed", "open", "activity", "preferences", "thread", "minimized", "hidden window", "offline"):
        if surface != "closed":
            app.select(f"role=AXCell;label={other_name}")
            steps.wait_open(t, app, other_name)
        if surface == "activity":
            tile = t.wait("the Activity rail", lambda: activity_tile(app), 10)
            app.press(f"path={tile['path']}")
            app.wait_for("Activity covers the conversation", 10, role="AXHeading", exact="Activity")
        if surface == "preferences":
            app.menu("Fabric/Settings…")
            app.wait_for("Preferences covers the conversation", 15, role="AXCell", exact="Notifications")
        if surface == "minimized":
            app.menu("Window/Minimize")
        if surface == "hidden window":
            app.press("role=AXButton;subrole=AXCloseButton")
        if surface in ("minimized", "hidden window"):
            t.wait(f"the {surface} to be offscreen", lambda: windows_on_screen(app.pid) == 0, 10)
        marker = f"Message click {surface} {secrets.token_hex(5)}"
        root = None
        content = {"body": marker}
        if surface == "thread":
            root = send(alice, room, {"body": "A thread followed by the signed-in user"})
            content["m.relates_to"] = {"rel_type": "m.thread", "event_id": root}
            content["m.mentions"] = {"user_ids": [alice.user_id]}
        event = []
        notified(t, log, lambda: event.append(send(bob, room, content)), f"the {surface} message notification")
        if surface == "offline":
            server.stop()
        banner_action(t, marker, "press")
        if surface == "closed":
            pid = t.wait("the cold click to start the test copy with a window",
                         lambda: next((p for p in interfaces(t) if p not in running and p != agent and windows_on_screen(p) > 0), None), 25)
            cold = t.adopt(pid)
            steps.wait_transcript_shows(t, cold, name, marker, 20)
            cold.quit()
            app = t.launch()
            continue
        t.wait(f"the {surface} click to highlight its visible message", lambda: flashing(app, event[0], room, root), 10, interval=0.04)
        t.wait("Fabric's conversation window is onscreen after the click", lambda: windows_on_screen(app.pid) > 0, 10)
        capture(app, f"message-notice-{surface.replace(' ', '-')}")
        if surface != "thread":
            steps.wait_open(t, app, name)
        if surface == "preferences":
            t.check(app.find(role="AXCell", exact="Notifications") is None, "Preferences gave way to the notified message")


@row("E5", "Reply from the notification", notifications=True, unlocked=True)
def e5(t: Row) -> None:
    owner_away(t)
    server, alice, bob, app, log = setup(t)
    before = notify.int_frontmost()
    t.cleanups.append(lambda: notify.give_back(before))
    for phase in ("app open", "agent only"):
        room = joined_room(t, alice, bob, f"Reply {phase} {secrets.token_hex(2)}", app=app)
        if phase == "agent only":
            quit_to_agent(t, app)
        text = f"answer me {phase} {secrets.token_hex(3)}"
        post, sent = notified(t, log, lambda: bob.send_text(room, text), f"the notification ({phase})")
        reply = f"replied from the banner {phase} {secrets.token_hex(3)}"
        banner_action(t, text, "reply", reply)
        found = t.wait(f"alice's reply on the server ({phase})",
                       lambda: [m for m in bob.texts(room) if reply in (m["body"] or "") and m["sender"] == alice.user_id], 30)
        time.sleep(3)
        copies = [m for m in bob.texts(room) if reply in (m["body"] or "")]
        t.check(len(copies) == 1, f"{phase}: the server holds alice's reply “{reply}” exactly once "
                                  f"(event {found[0]['event_id']}, {len(copies)} copies 3 s later)")
        notify.give_back(before)
