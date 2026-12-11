"""Message landing through the isolated bundle's actual macOS URL event."""
import json
from pathlib import Path
import subprocess
import threading
import time
import uuid

import backends
import kit
import matrix
import nio_peers
import rows_a6
import rows_b6
import rows_b7
import rows_b30
import rows_f4
import rows_polish_conversation
from rows_d8 import Proxy
import steps


def uri(room, event):
    kind = "r" if room.startswith("#") else "roomid"
    return f"matrix:{kind}/{matrix.quote(room[1:])}/e/{matrix.quote(event[1:])}?via=localhost"


def bundle_open(t, link, app=None):
    # Never hand a URL to the default handler. Validate the test identity and use the exact isolated bundle path.
    env = t.launch_environment("timer", kit.DEFAULT_ATTENTION, False)
    t.refuse_unless_contained(env)
    bundle = t.bundle.resolve()
    program = bundle / "Contents/MacOS/Fabric"
    if not bundle.is_relative_to(t.instance.folder.resolve()) or (app and kit.executable(app.pid) != str(program)):
        raise kit.SetupError("URL delivery is limited to this row’s isolated Fabric bundle")
    if not link.startswith(("matrix:", "https://matrix.to/#/")):
        raise kit.SetupError("the row only opens Matrix links generated from its dummy server")
    argv = ["/usr/bin/open", "-g", "-a", str(bundle)]
    if app is None:
        for key, value in env.items():
            argv += ["--env", f"{key}={value}"]
    argv.append(link)
    if app is None:
        argv += ["--args", *kit.copy_launch_arguments(t.suite_arguments(), ["-AppleInterfaceStyle", "Dark"], ["--no-agent-registration"])]
    result = subprocess.run(argv, text=True, capture_output=True, timeout=15)
    t.check(result.returncode == 0, f"the isolated bundle received the URL ({result.stderr.strip()})")
    if app:
        return app
    pid = t.wait("the cold test copy's PID", lambda: next((pid for pid in kit.processes_under(t.app_folder)
                     if kit.executable(pid) == str(program) and "--fabric-role=agent" not in kit.command_of(pid)), None), 20)
    app = kit.App(t, pid, socket=Path(env["FABRIC_SUITE_DRIVER"]))
    t.apps.append(app)
    return app


def rows(app):
    answer = app.ax("rows", backend=backends.IN_APP, check=False, quick=True)
    return [json.loads(line) for line in answer.stdout.splitlines() if line.startswith("{")]


def flashing(app, event, room, thread=None):
    return next((r for r in rows(app) if r.get("event") == event and r.get("room") == room
                 and r.get("thread") == thread and r.get("shown") and r.get("jumpFlash")), None)


def send(user, room, content):
    return user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{uuid.uuid4().hex}",
                     {"msgtype": "m.text", **content})["event_id"]


def edit(user, room, event, text):
    return send(user, room, {"body": "* " + text, "m.new_content": {"msgtype": "m.text", "body": text},
                            "m.relates_to": {"rel_type": "m.replace", "event_id": event}})


def joined(owner, person, label):
    room = owner.create_room(label, invite=[person.user_id])
    person.join(room)
    return room


def flash_check(t, app, title, action, event, room, thread=None, picture=False):
    rows_b30.record(app, "start")
    try:
        action()
        t.wait(f"visible highlight on {title}", lambda: flashing(app, event, room, thread), 20, interval=0.04)
        if picture:
            app.in_app_picture(title, title, including_sheets=True)
        t.wait(f"{title} highlight to end", lambda: not flashing(app, event, room, thread), 4, interval=0.07)
    finally:
        ticks = rows_b30.record(app, "stop")
    (t.folder / (title + ".json")).write_text(json.dumps(ticks))
    matching = [(tick, row) for tick in ticks for row in tick["rows"]
                if row.get("event") == event and row.get("room") == room and row.get("thread") == thread]
    seen = [tick["at"] for tick, row in matching if row.get("jumpFlash") and row.get("shown")]
    t.check(len(seen) >= 20, f"{title} used a transient flash on the visible target")
    elapsed = max(seen) - min(seen)
    t.check(0.7 <= elapsed <= 1.45, f"{title} highlight was visible for {elapsed:.2f} s")
    return ticks, matching


@kit.row("DEEP1", "OS message links land, animate and reject malformed targets", unlocked=True)
def main_links(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room, other = joined(bob, alice, "Link targets"), joined(bob, alice, "Different conversation")
    msg = [bob.send_text(room, f"Link target {i:02d}") for i in range(70)]
    reply = send(bob, room, {"body": "Reply for comparison", "m.relates_to": {"m.in_reply_to": {"event_id": msg[31]}}})
    edited = edit(bob, room, msg[64], "Original with updated text")
    app = t.launch(agent=False, arguments=["-AppleInterfaceStyle", "Dark"])
    steps.sign_in(t, app, server, alice)
    rows_b7.open_room(t, app, "Different conversation")
    flash_check(t, app, "old-cross-room", lambda: bundle_open(t, uri(room, msg[29]), app), msg[29], room, picture=True)
    warm, _ = flash_check(t, app, "warm-same-room", lambda: bundle_open(t, rows_b7.permalink(room, reply), app), reply, room, picture=True)
    def show_original():
        rows_polish_conversation.message_action(t, app, "Reply for comparison", "Show Original")
    original, _ = flash_check(t, app, "reply-original", show_original, msg[31], room, picture=True)
    for label, ticks in [("message link", warm), ("Show Original", original)]:
        t.check(has_scroll_before_flash(ticks, room), f"{label} scrolled through intermediate positions before flashing")
    flash_check(t, app, "edit-permalink", lambda: bundle_open(t, uri(room, edited), app), msg[64], room)
    steps.wait_open(t, app, "Link targets")
    bundle_open(t, uri(other, msg[64]), app)
    t.wait("wrong-room link refusal", lambda: steps.shows_anywhere(app, "linked message couldn't be found"), 10)
    bundle_open(t, uri(room, msg[64]).split("?", 1)[0] + "/extra/segment", app)
    t.wait("malformed URL refusal", lambda: steps.shows_anywhere(app, "Fabric can't open this link"), 10)
    app.press("role=AXButton;exact=OK")
    steps.wait_open(t, app, "Link targets")

    words = "Message link shared in a conversation"
    rows_b7.send_link(bob, other, rows_b7.permalink(room, msg[64]), words)
    rows_b7.open_room(t, app, "Different conversation")
    t.wait("the shared permalink inside the transcript", lambda: app.find(role="AXLink", exact=words), 15)
    flash_check(t, app, "in-message-permalink", lambda: app.press(f"role=AXLink;exact={words}"), msg[64], room)


@kit.row("DEEP2", "Cold links and older thread links land on the reply", unlocked=True)
def thread_and_cold(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    other = joined(bob, alice, "Cold start")
    room = joined(bob, alice, "Thread targets")
    root = bob.send_text(room, "The linked thread root")
    reply = rows_b6.send_in_thread(bob, room, root, root, "Old thread reply")
    latest = reply
    for i in range(55):
        latest = rows_b6.send_in_thread(bob, room, root, latest, f"Thread filler {i:02d}")
    for i in range(45):
        bob.send_text(room, f"Channel filler {i:02d}")
    app = t.launch(agent=False, arguments=["-AppleInterfaceStyle", "Dark"])
    steps.sign_in(t, app, server, alice)
    rows_b7.open_room(t, app, "Cold start")
    flash_check(t, app, "fetched-thread-reply", lambda: bundle_open(t, uri(room, reply), app), reply, room, root, picture=True)
    app.resize(920, 640)
    flash_check(t, app, "repeat-thread-link", lambda: bundle_open(t, uri(room, reply), app), reply, room, root)
    app.quit()
    body = bob.send_text(other, "Cold launch linked message")
    reopened = bundle_open(t, uri(other, body))
    t.wait("the cold launch to show its linked message", lambda: any(r.get("event") == body and r.get("shown") for r in rows(reopened)), 25)
    steps.wait_open(t, reopened, "Cold start")


class HeldContext(Proxy):
    def __init__(self, row, server, event):
        self.event = event
        self.arrived = threading.Event()
        self.release = threading.Event()
        super().__init__(row, server.port, row.instance.port_base + 7)

    def rewrite(self, method, bare, data):
        if method == "GET" and bare.endswith("/context/" + self.event):
            self.arrived.set()
            self.release.wait(20)
        return data


@kit.row("DEEP3", "A later link supersedes a delayed one and joining requires consent", unlocked=True)
def race_alias_and_missing(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = joined(bob, alice, "Delayed destination")
    other = joined(bob, alice, "Latest destination")
    alias = "#linked-destination:localhost"
    bob.call("PUT", f"/_matrix/client/v3/directory/room/{matrix.quote(alias)}", {"room_id": other})
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(other)}/state/m.room.canonical_alias", {"alias": alias})
    winner = bob.send_text(other, "Most recent link wins")
    slow = bob.send_text(room, "Stale context target")
    for n in range(65):
        bob.send_text(room, f"Past stale target {n}")
    probe = HeldContext(t, server, slow)
    app = t.launch(agent=False, arguments=["-AppleInterfaceStyle", "Dark"])
    steps.sign_in(t, app, probe, alice)
    rows_b7.open_room(t, app, "Latest destination")
    try:
        bundle_open(t, uri(room, slow), app)
        t.wait("the old link's context held at the server", probe.arrived.is_set, 12)
        flash_check(t, app, "superseding-alias", lambda: bundle_open(t, uri(alias, winner), app), winner, other)
    finally:
        probe.release.set()
    t.wait("the delayed context request finishes", lambda: any(
        r["path"].endswith("/context/" + slow) and r["status"] == 200 for r in probe.requests), 15)
    steps.wait_open(t, app, "Latest destination")
    t.check(not any(r.get("jumpFlash") and r.get("event") == slow for r in rows(app)), "a stale response never lands again")

    bundle_open(t, uri(other, "$missing-in-test"), app)
    t.wait("missing event wording", lambda: steps.shows_anywhere(app, "linked message couldn't be found"), 20)
    steps.wait_open(t, app, "Latest destination")

    outsider_room = bob.create_room("Join-only message room", preset="public_chat")
    outsider_event = bob.send_text(outsider_room, "Message visible after joining")
    bundle_open(t, uri(outsider_room, outsider_event), app)
    t.wait("the join confirmation", lambda: app.find(role="AXButton", exact="Join"), 12)
    t.check(outsider_room not in alice.call("GET", "/_matrix/client/v3/joined_rooms")["joined_rooms"], "opening the link did not join automatically")
    flash_check(t, app, "consented-join", lambda: app.press("role=AXButton;exact=Join"), outsider_event, outsider_room)
    steps.wait_open(t, app, "Join-only message room")

    invited = bob.create_room("Invited message room", invite=[alice.user_id])
    invited_event = bob.send_text(invited, "A message behind an invitation")
    steps.wait_listed(t, app, "Invited message room")
    bundle_open(t, uri(invited, invited_event), app)
    t.wait("the invitation's join confirmation", lambda: app.find(role="AXButton", exact="Join"), 12)
    t.check(bob.membership(invited, alice.user_id) == "invite", "the message link left the invitation pending until consent")
    flash_check(t, app, "invited-join", lambda: app.press("role=AXButton;exact=Join"), invited_event, invited)


def has_scroll_before_flash(ticks, room):
    """Tracks the same displayed event across frames, so a single instant jump cannot pass as an animation."""
    offsets = {}
    for tick in ticks:
        for row in tick["rows"]:
            if row.get("room") != room or row.get("thread") or not row.get("shown") or not row.get("event"):
                continue
            if row.get("jumpFlash"):
                return any(len(positions) >= 4 for positions in offsets.values())
            offsets.setdefault(row["event"], set()).add(row["frame"][1])
    return False


@kit.row("DEEP4", "An outside message link respects the signed-in account", unlocked=True)
def multiple_accounts(t):
    server = t.server()
    alice, carol, bob = (server.register(name) for name in ("alice", "carol", "bob"))
    private = joined(bob, alice, "Alice-only destination")
    shared = bob.create_room("Shared destination", invite=[alice.user_id, carol.user_id])
    alice.join(shared)
    carol.join(shared)
    alice_target = bob.send_text(private, "In Alice’s account only")
    both = bob.send_text(shared, "The shared target")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    rows_f4.add_account(t, app, alice)
    steps.sign_in(t, app, server, carol)
    steps.wait_listed(t, app, "Shared destination")
    t.wait("Carol's account in view", lambda: rows_a6.account_tile(app, carol), 15)
    flash_check(t, app, "sole-matching-account", lambda: bundle_open(t, uri(private, alice_target), app), alice_target, private)
    steps.wait_open(t, app, "Alice-only destination")
    t.wait("Alice's account in view", lambda: rows_a6.account_tile(app, alice), 15)

    bundle_open(t, uri(shared, both), app)
    t.wait("the account chooser", lambda: steps.shows_anywhere(app, "Open this link in which account?"), 15)
    app.press("role=AXButton;exact=Cancel")
    steps.wait_open(t, app, "Alice-only destination")
    bundle_open(t, uri(shared, both), app)
    t.wait("the chooser again", lambda: steps.shows_anywhere(app, "Open this link in which account?"), 15)
    flash_check(t, app, "chosen-account", lambda: app.press("role=AXButton;exact=Open"), both, shared)


@kit.row("DEEP5", "A link to an encrypted message lands on its decrypted text", unlocked=True)
def encrypted_link(t):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    peer = nio_peers.NioHost(t).open(bob)
    peer.call("ext_ei_verify_identity", password=bob.password)
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, server, alice)
    t.wait("the test device keys", lambda: steps.keys_uploaded(alice, device), 60)
    room = peer.call("create_room", name="Encrypted destination", invite=[alice.user_id], encrypted=True)["room_id"]
    alice.join(room)
    steps.wait_listed(t, app, "Encrypted destination")
    rows_b7.open_room(t, app, "Encrypted destination")
    text = "The encrypted link opens this text"
    target = peer.call("send_text", room=room, body=text)["event_id"]
    steps.wait_transcript_shows(t, app, "Encrypted destination", text, timeout=60)
    joined(bob, alice, "Another encrypted link source")
    rows_b7.open_room(t, app, "Another encrypted link source")
    t.check(alice.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/event/{matrix.quote(target)}")["type"] == "m.room.encrypted",
            "the dummy server holds ciphertext")
    flash_check(t, app, "encrypted-target", lambda: bundle_open(t, uri(room, target), app), target, room)
    steps.wait_transcript_shows(t, app, "Encrypted destination", text)
