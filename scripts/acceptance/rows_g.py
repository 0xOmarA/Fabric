"""G. Calls, against the aiortc call peer (`callpeer.py`) over the row's own homeserver (tuwunel or Synapse).

G1 to G5 need no notification and run on the instance's own identity; the call parts that need a delivered notification
(an incoming call's ring, the missed call of one nobody answered) are G6, a notification row, which reads the test
identity's permission first and is skipped while the owner has not given it.

The bundle is a `--suite gui` copy: its calls use the silent audio device (a synthetic tone in place of the microphone,
received audio decoded and dropped), no camera, no screen capture, and its notifications carry no sound, so no row
touches a real device, makes a sound or raises a permission prompt. The runner never activates the app, so the ring
mirror (shown only while Fabric is the active app, DESIGN.md 3.25.3) never appears: a received call is answered with
the conversation header's Join, which is the same action, and its ring is checked where the system delivered it."""

from __future__ import annotations

import base64
import hashlib
import json
import re
import hmac
import secrets
import socket
import struct
import threading
import time
from typing import Any, Dict, List, Optional, Tuple

import backends
import callpeer
import kit
import matrix
import notify
import steps
from kit import Fail, Row, row


def sign_in(t: Row, app: kit.App, server: kit.Server, alice: matrix.User) -> None:
    """Signs Alice in and skips the first-run pages when the build shows them (a build without them shows none)."""
    steps.sign_in(t, app, server, alice, keep_first_run=True)
    steps.skip_first_run(t, app, required=False)


def call_room(t: Row, app: kit.App, alice: matrix.User, bob: matrix.User) -> str:
    """Bob's one-to-one room with Alice, opened in the window."""
    return steps.open_room(t, app, alice, bob, f"Call room {secrets.token_hex(2)}")


PLAYOUT_LINE = re.compile(r"silent audio device stopped playout: (\d+) voiced frames, loudest (\d+), (\d+) Hz")


def playouts(t: Row, app: kit.App) -> List[Tuple[int, int, int]]:
    """Voiced frames, peak and pitch of each playout session. Nothing reaches a speaker in a suite bundle."""
    entries = t.log(f'processID == {app.pid} AND eventMessage BEGINSWITH "silent audio device stopped playout"')
    return [(int(m[1]), int(m[2]), int(m[3])) for e in entries if (m := PLAYOUT_LINE.search(e["eventMessage"])) and int(m[1])]


def check_playout(t: Row, record: Tuple[int, int, int]) -> None:
    frames, peak, pitch = record
    t.check(frames >= 12_000 and peak > 500 and 420 <= pitch <= 460,
            f"Fabric decoded the peer's 440 Hz tone at {pitch} Hz ({frames} voiced samples, peak {peak})")


def place_from_header(t: Row, app: kit.App) -> None:
    """Presses the conversation header's call button once it can be pressed, as a person starts a voice call. Right after
    a conversation opens the button is drawn disabled until the app has read who the call would go to; a person sees
    it greyed and waits, so the row waits for it to be enabled too."""
    def enabled() -> Optional[dict]:
        button = app.find(role="AXButton", label="Start Voice Call with")
        return button if button and button.get("enabled") else None
    t.wait("the header's call button to be enabled", enabled, 20)
    app.press("role=AXButton;label=Start Voice Call with")


@row("G1", "Voice call placed, received, answered, ended", unlocked=True)
def g1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    peer = callpeer.start(t, server, bob, auto_answer=True)
    app = t.launch()
    sign_in(t, app, server, alice)
    room = call_room(t, app, alice, bob)

    # Placed from the header's call button, answered by aiortc, heard both ways, ended with Leave Call.
    started = time.monotonic()
    place_from_header(t, app)
    invite = t.wait("Alice's m.call.invite on the server",
                    lambda: [e for e in callpeer.call_events(bob, room, "invite") if e["sender"] == alice.user_id], 15)[0]
    call_id = invite["content"]["call_id"]
    t.note(f"the header's call button sent m.call.invite {call_id} (version {invite['content'].get('version')}) "
           f"{time.monotonic() - started:.1f} s after the press")
    callpeer.wait_phase(t, peer, "connected", 30, call_id)
    heard = t.wait("aiortc to hear Fabric's audio", lambda: peer.matching("audio_heard", lambda d: d.get("call_id") == call_id), 30)
    stats = peer.send("stats")
    t.check(stats["inbound_packets"]["audio"] > 0 and stats["outbound_packets"]["audio"] > 0,
            f"aiortc connected to Fabric's call and heard {heard[0]['frames']} audio frames of Fabric's synthetic tone; "
            f"it received {stats['inbound_packets']['audio']} and sent {stats['outbound_packets']['audio']} audio packets")
    app.wait_for("the call window's Leave Call", 15, role="AXButton", label="hangUp")
    from rows_activity_inbox import capture
    original = t.room_name
    hangup = app.find(role="AXButton", label="hangUp")
    call_window = hangup["path"].split("/")[0] + "/"
    close = next(n for n in app.tree(30) if n["path"].startswith(call_window) and n.get("subrole") == "AXCloseButton")
    app.press("path=" + close["path"])
    side = "Greenhouse repairs"
    alice.create_room(side)
    steps.wait_listed(t, app, side)
    app.select("role=AXCell;label=" + side)
    steps.wait_open(t, app, side)
    back = app.wait_for("the docked active call", 12, role="AXButton", label="callCapsule.showWindow")
    help_text = back.get("help", "")
    if not help_text:
        import json
        audit = [json.loads(line) for line in app.ax("audit", backend=backends.OUTSIDE).stdout.splitlines() if line.startswith("{")]
        help_text = next((n.get("help", "") for n in audit if n.get("identifier") == "callCapsule.showWindow"), "")
    t.check((original in help_text or "bob" in help_text.lower()) and side not in help_text,
            f"the return control identifies the original call: {help_text}")
    app.ax("focus", "path=" + back["path"])
    capture(app, "active-call-in-another-room")
    app.press("id=callCapsule.showWindow")
    app.wait_for("the original call window reopens", 8, role="AXButton", label="hangUp")
    capture(app, "returned-to-call", window_of="id=hangUp")
    app.press("role=AXButton;id=hangUp")
    ended = callpeer.wait_phase(t, peer, "ended", 15, call_id)
    hangups = [e for e in callpeer.call_events(bob, room, "hangup") if e["content"].get("call_id") == call_id]
    t.check(bool(hangups) and hangups[0]["sender"] == alice.user_id,
            f"Leave Call in the call window sent m.call.hangup ({hangups[0]['content'].get('reason') if hangups else '-'}); "
            f"aiortc's call ended as {ended.get('end_reason')}")
    # Heard on Fabric's side too: the silent device pulled aiortc's decoded audio, and it was not silence.
    first = t.wait("the silent audio device's playout record after the placed call",
                   lambda: playouts(t, app), 30, interval=2)[-1]
    check_playout(t, first)

    # Received: aiortc calls, Join in the conversation header answers, aiortc hangs up. (The ring's notification is G6.)
    app.select("role=AXCell;label=" + original)
    steps.wait_open(t, app, original)
    placed = peer.send("call", {"room": room, "video": False, "invitee": alice.user_id})
    incoming = placed["call_id"]
    app.wait_for("the header's Join", 15, role="AXButton", exact="Join")
    app.press("role=AXButton;exact=Join")
    answers = t.wait("Alice's m.call.answer on the server",
                     lambda: [e for e in callpeer.call_events(bob, room, "answer") if e["content"].get("call_id") == incoming], 15)
    callpeer.wait_phase(t, peer, "connected", 30, incoming)
    heard = t.wait("aiortc to hear Fabric's answer audio",
                   lambda: peer.matching("audio_heard", lambda d: d.get("call_id") == incoming), 30)
    t.check(answers[0]["sender"] == alice.user_id,
            f"Join answered with m.call.answer from {alice.user_id}; aiortc connected and heard {heard[0]['frames']} frames")
    peer.send("hangup", {"reason": "user_hangup"})
    took = steps.wait_shows_anywhere(t, app, "The other person ended the call", 15)
    t.note(f"aiortc hung up; the call window said “The other person ended the call” {took:.1f} s later")
    second = t.wait("the silent audio device's playout record after the received call",
                    lambda: playouts(t, app)[1:], 30, interval=2)[-1]
    check_playout(t, second)


@row("G9", "Repeated voice calls keep their pitch and mute independently", unlocked=True)
def g9(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    peer = callpeer.start(t, server, bob, auto_answer=True)
    app = t.launch()
    sign_in(t, app, server, alice)
    room = call_room(t, app, alice, bob)
    previous_ids = set()
    for index in range(12):
        if index % 2 == 0:
            place_from_header(t, app)
            call_id = t.wait("the new outgoing call reaches the peer",
                             lambda: [e["call_id"] for e in peer.matching("call_state")
                                      if e["phase"] == "connected" and e["call_id"] not in previous_ids], 30)[-1]
        else:
            call_id = peer.send("call", {"room": room, "video": False, "invitee": alice.user_id})["call_id"]
            app.wait_for("Join", 15, role="AXButton", exact="Join")
            app.press("role=AXButton;exact=Join")
        previous_ids.add(call_id)
        callpeer.wait_phase(t, peer, "connected", 30, call_id)
        t.wait("a second of audible audio from Fabric", lambda: peer.matching("audio_heard", lambda e: e["call_id"] == call_id), 30)
        app.wait_for("connected call controls", 15, role="AXButton", label="hangUp")
        if index in (0, 5, 10):
            app.press("role=AXButton;id=microphone")
            muted = t.wait("aiortc to receive 400 ms of silence after mute",
                           lambda: (stats if (stats := peer.send("stats"))["audio_silent_streak"] >= 20 else None), 10)
            app.press("role=AXButton;id=microphone")
            t.wait("aiortc to hear Fabric again after unmute",
                   lambda: peer.send("stats")["audio_voiced_frames"] >= muted["audio_voiced_frames"] + 20, 10)
            t.note("the peer's decoded audio went silent on mute and returned on unmute")
        if index % 3 == 1:
            peer.send("hangup", {"reason": "user_hangup"})
        else:
            app.press("role=AXButton;id=hangUp")
        callpeer.wait_phase(t, peer, "ended", 15, call_id)
        record = t.wait("fresh Fabric playout measurements for this call",
                        lambda: playouts(t, app)[index:], 15)[0]
        check_playout(t, record)


@row("G3", "Answered elsewhere stops the ring; both sides calling at once", unlocked=True)
def g3(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    peer = callpeer.start(t, server, bob, auto_answer=False)
    app = t.launch()
    sign_in(t, app, server, alice)
    room = call_room(t, app, alice, bob)

    # Answered on another device: Alice's own registration device answers; the ring here (the header's Join) stops and
    # nothing is sent. (The ring's notification is G6.)
    placed = peer.send("call", {"room": room, "video": False, "invitee": alice.user_id})
    incoming = placed["call_id"]
    app.wait_for("the header's Join", 15, role="AXButton", exact="Join")
    alice.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.call.answer/{secrets.token_hex(8)}",
               {"call_id": incoming, "party_id": "ALICEPHONE", "version": "1", "answer": {"type": "answer", "sdp": "v=0\r\n"}})
    t.wait("the header's Join to go", lambda: app.find(role="AXButton", exact="Join") is None
           and app.find(role="AXGroup", exact="Conversation header") is not None, 15)
    time.sleep(2)
    answers = [e for e in callpeer.call_events(bob, room, "answer") if e["content"].get("call_id") == incoming]
    # The read that finds no answer of Fabric's must find the other device's: otherwise it read nothing.
    t.check(any(e["content"].get("party_id") == "ALICEPHONE" for e in answers),
            f"the server's history holds the answer of Alice's other device for {incoming}")
    fabric_answers = [e for e in answers if e["content"].get("party_id") != "ALICEPHONE"]
    steps.find_absent(app, dict(role="AXGroup", exact="Conversation header"), role="AXButton", label="hangUp")
    t.check(not fabric_answers,
            "Alice's other device answered aiortc's call: the header's Join went, no call window opened and Fabric sent "
            "no m.call.answer of its own")
    peer.send("hangup", {"reason": "user_hangup"})
    callpeer.wait_phase(t, peer, "ended", 15, incoming)

    # Glare: aiortc stops syncing, Fabric calls from the header, aiortc calls with a lesser call ID before it has seen
    # Fabric's, then syncs again: both keep the lesser call (aiortc's), hang up the greater, and the call connects.
    peer.send("stop_sync")
    place_from_header(t, app)
    mine = t.wait("Fabric's invite on the server",
                  lambda: [e for e in callpeer.call_events(bob, room, "invite") if e["sender"] == alice.user_id], 15)[-1]
    fabric_call = mine["content"]["call_id"]
    lesser = "0" + secrets.token_hex(8)
    peer.send("configure", {"auto_answer": True})
    peer.send("glare_invite", {"room": room, "call_id": lesser, "video": False, "invitee": alice.user_id})
    peer.send("start_sync")
    callpeer.wait_phase(t, peer, "connected", 30, lesser)
    hangups = t.wait("Fabric's hangup of its own, greater call",
                     lambda: [e for e in callpeer.call_events(bob, room, "hangup")
                              if e["content"].get("call_id") == fabric_call and e["sender"] == alice.user_id], 15)
    answers = [e for e in callpeer.call_events(bob, room, "answer") if e["content"].get("call_id") == lesser]
    heard = t.wait("aiortc to hear Fabric on the surviving call",
                   lambda: peer.matching("audio_heard", lambda d: d.get("call_id") == lesser), 30)
    t.check(bool(answers) and answers[0]["sender"] == alice.user_id,
            f"glare: Fabric's call {fabric_call} and aiortc's {lesser} crossed; Fabric hung up its own "
            f"({hangups[0]['content'].get('reason')}) and answered aiortc's lesser call, which connected with "
            f"{heard[0]['frames']} audio frames heard at aiortc")
    app.press("role=AXButton;id=hangUp")
    callpeer.wait_phase(t, peer, "ended", 15, lesser)


class TurnStub:
    """A UDP listener in place of a TURN server: answers each unauthenticated Allocate with a 401 challenge (REALM,
    NONCE) and records the USERNAME of each authenticated retry, which is the credential WebRTC was handed, with the
    whole request, so its MESSAGE-INTEGRITY can be checked against the password (`integrity_holds`)."""

    REALM = b"fabric"

    def __init__(self, port: int):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(("127.0.0.1", port))
        self.sock.settimeout(0.5)
        self.usernames: List[str] = []
        # Each authenticated Allocate: its USERNAME and the request's bytes.
        self.authenticated: List[Tuple[str, bytes]] = []
        self.allocates = 0
        self.running = True
        self.thread = threading.Thread(target=self._serve, daemon=True)
        self.thread.start()

    def _serve(self) -> None:
        while self.running:
            try:
                data, peer = self.sock.recvfrom(2048)
            except socket.timeout:
                continue
            except OSError:
                return
            if len(data) < 20:
                continue
            kind, length, cookie = struct.unpack("!HHI", data[:8])
            if kind != 0x0003 or cookie != 0x2112A442:
                continue
            self.allocates += 1
            transaction = data[8:20]
            username = self._attribute(data[20:20 + length], 0x0006)
            if username is not None:
                self.usernames.append(username.decode(errors="replace"))
                self.authenticated.append((username.decode(errors="replace"), bytes(data)))
            attributes = self._encode(0x0009, struct.pack("!HBB", 0, 4, 1) + b"Unauthorized")
            attributes += self._encode(0x0014, self.REALM)
            attributes += self._encode(0x0015, b"nonce" + secrets.token_hex(4).encode())
            header = struct.pack("!HHI", 0x0113, len(attributes), 0x2112A442) + transaction
            self.sock.sendto(header + attributes, peer)

    @staticmethod
    def _attribute(body: bytes, wanted: int) -> Optional[bytes]:
        offset = 0
        while offset + 4 <= len(body):
            kind, length = struct.unpack("!HH", body[offset:offset + 4])
            if kind == wanted:
                return body[offset + 4:offset + 4 + length]
            offset += 4 + length + (-length % 4)
        return None

    @classmethod
    def integrity_holds(cls, message: bytes, username: str, password: str) -> bool:
        """Whether `message`'s MESSAGE-INTEGRITY (0x0008) is the HMAC-SHA1 of the message up to it, under the long-term
        credential key MD5(username:realm:password) (RFC 5389 15.4, 10.2.2): the header's length counts up to the end
        of that attribute, as the sender computed it before any FINGERPRINT."""
        offset = 20
        while offset + 4 <= len(message):
            kind, length = struct.unpack("!HH", message[offset:offset + 4])
            if kind == 0x0008 and length == 20:
                end = offset + 4 + 20
                covered = message[:2] + struct.pack("!H", end - 20) + message[4:offset]
                key = hashlib.md5(f"{username}:{cls.REALM.decode()}:{password}".encode()).digest()
                return hmac.compare_digest(hmac.new(key, covered, hashlib.sha1).digest(), message[offset + 4:end])
            offset += 4 + length + (-length % 4)
        return False

    @staticmethod
    def issued_password(secret: str, username: str) -> str:
        """The password a homeserver issues with a time-limited TURN `username` under the shared `secret`: the base64
        HMAC-SHA1 of the username (the TURN REST credentials tuwunel and Synapse both hand out). Each request to
        /voip/turnServer gets a username with its own expiry, so Fabric's and the row's differ by the seconds between
        them, and each username has its own password."""
        return base64.b64encode(hmac.new(secret.encode(), username.encode(), hashlib.sha1).digest()).decode()

    @staticmethod
    def _encode(kind: int, value: bytes) -> bytes:
        return struct.pack("!HH", kind, len(value)) + value + b"\x00" * (-len(value) % 4)

    def stop(self) -> None:
        self.running = False
        self.sock.close()


def turn_settings(t: Row, uri: str, secret: str, lifetime: int) -> List[str]:
    """The settings that make the run's homeserver hand out TURN at `uri`, signed with the shared `secret`, the
    credentials living `lifetime` seconds, each in the server's own words: tuwunel's TOML keys, Synapse's YAML ones."""
    if t.instance.homeserver == "synapse":
        return [f'turn_uris: ["{uri}"]', f'turn_shared_secret: "{secret}"', f"turn_user_lifetime: {lifetime}s"]
    return [f'turn_uris = ["{uri}"]', f'turn_secret = "{secret}"', f"turn_ttl = {lifetime}"]


@row("G4", "TURN servers from the homeserver", unlocked=True)
def g4(t: Row) -> None:
    port = t.instance.port_base + 9
    secret = "acceptance-turn"
    stub = TurnStub(port)
    t.cleanups.append(stub.stop)
    server = t.server(extra_config=turn_settings(t, f"turn:127.0.0.1:{port}?transport=udp", secret, 86400))
    alice, bob = server.register("alice"), server.register("bob")
    issued = alice.call("GET", "/_matrix/client/v3/voip/turnServer")
    # Fabric asks /voip/turnServer itself, later, and gets a username with a later expiry and that username's own
    # password: the row checks each Allocate against the password the homeserver issues for the username it carries,
    # derived as the server derives it, once that derivation is seen to give the server's own answer.
    t.check(issued["password"] == TurnStub.issued_password(secret, issued["username"]),
            f"the homeserver's /voip/turnServer password for “{issued['username']}” is the base64 HMAC-SHA1 of that "
            f"username under the shared secret, so the row can tell the password issued for any username of Alice's")
    peer = callpeer.start(t, server, bob, auto_answer=True)
    app = t.launch(agent=False)
    sign_in(t, app, server, alice)
    call_room(t, app, alice, bob)
    place_from_header(t, app)
    names = t.wait("WebRTC's authenticated TURN Allocate at the homeserver's TURN address",
                   lambda: stub.usernames, 30)
    expected_user = issued["username"].split(":", 1)[-1]
    t.check(all(name.endswith(":" + expected_user) or name == issued["username"] for name in names),
            f"the homeserver's /voip/turnServer named turn:127.0.0.1:{port}; Fabric's WebRTC sent {stub.allocates} "
            f"TURN Allocate requests there, the authenticated ones with the homeserver's time-limited username "
            f"(“{names[0]}”, the server issues “<expiry>:{expected_user}”). No relay is allocated: the listener only "
            f"challenges, as no TURN server is among the test tools")
    # The username alone does not show WebRTC got the password: each authenticated Allocate must carry a
    # MESSAGE-INTEGRITY made with the homeserver's password for that username.
    signed = [(name, TurnStub.integrity_holds(data, name, TurnStub.issued_password(secret, name)))
              for name, data in stub.authenticated]
    t.check(bool(signed) and all(ok for _, ok in signed),
            f"each of the {len(signed)} authenticated Allocates carries a MESSAGE-INTEGRITY made with the password the "
            f"homeserver issues for its username (HMAC-SHA1 under MD5(username:fabric:password)): "
            f"{[(name, ok) for name, ok in signed]}; the row's own request was issued “{issued['username']}”")
    callpeer.wait_phase(t, peer, "connected", 30)
    app.press("role=AXButton;id=hangUp")


@row("G5", "Keypad tones reach the other side", unlocked=True)
def g5(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    peer = callpeer.start(t, server, bob, auto_answer=True, accept_tones=True)
    app = t.launch(agent=False)
    sign_in(t, app, server, alice)
    call_room(t, app, alice, bob)
    place_from_header(t, app)
    call = callpeer.wait_phase(t, peer, "connected", 30)
    t.wait("aiortc to hear Fabric", lambda: peer.matching("audio_heard"), 30)
    # More builds its menu in its action; a test copy keeps that menu instead of popping it up (a copy is never
    # frontmost, so a pop-up would track for good), and the in-app driver reads and picks what the press built.
    app.press("role=AXButton;id=more")
    built: List[Dict[str, Any]] = []

    def keypad_offered() -> bool:
        # A plain read, so the wait adds no step to the evidence; the step below is the one recorded.
        read = app.ax("popup-items", "role=AXButton;id=more", check=False, backend=backends.IN_APP)
        built[:] = [json.loads(line) for line in read.stdout.splitlines() if line.startswith("{")] if read.returncode == 0 else []
        return any(item.get("title") == "Show Keypad" and item.get("enabled") for item in built)

    try:
        t.wait("Show Keypad, enabled, in the More menu the press built", keypad_offered, 10)
    except Fail as failure:
        raise Fail(f"{failure}; the menu built: {[(i.get('title'), i.get('enabled')) for i in built] or 'none'}") from None
    items = app.in_app_menu_items("role=AXButton;id=more", "the More menu the press built")
    t.note(f"the More press built a menu of {[i.get('title') for i in items if not i.get('separator')]}")
    app.in_app_menu("role=AXButton;id=more", "Show Keypad", "the More menu the press built")
    app.wait_for("the keypad", 10, role="AXGroup", label="keypad")
    for key in "1#5":
        app.press(f"role=AXButton;id=keypad.{key}")
    tones = peer.send("expect_tones", {"count": 3, "call_id": call["call_id"]}, timeout=20)["tones"]
    t.check(tones == "1#5", f"the keypad's 1, # and 5 reached aiortc's own RFC 4733 reader as “{tones}”")
    app.press("role=AXButton;id=hangUp")


@row("G6", "An incoming call rings through the system's notification; one nobody answers leaves a missed call",
     notifications=True, unlocked=True)
def g6(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    peer = callpeer.start(t, server, bob, auto_answer=False)
    log = notify.SystemLog(t)
    app = t.launch()
    sign_in(t, app, server, alice)
    log.account = notify.account_key(t)
    room = call_room(t, app, alice, bob)
    sent = time.time()
    placed = peer.send("call", {"room": room, "video": False, "invitee": alice.user_id, "lifetime_ms": 30000})
    ring = log.wait_post("the ring notification of aiortc's call", sent, category="ring")[0]
    t.check(ring.kind == "c", log.describe(ring, sent) + f"; aiortc's call {placed['call_id']}, the ring kind `c`")
    missed = log.wait_post("the missed call once the 30 s invite ran out unanswered", sent, timeout=45, category="missedCall")[0]
    t.check(missed.kind == "k", log.describe(missed, sent) + "; nobody answered, so the ring ended as a missed call")
    # The caller ends its own invite once its lifetime ran out unanswered, as the spec's caller does (hangup with
    # invite_timeout); the aiortc peer does not by itself and refused the next call as busy (1129-051014-32c2).
    peer.send("hangup", {"reason": "invite_timeout", "call_id": placed["call_id"]})

    # Answered on Alice's other device: the ring's notification is first read in Notification Center, then leaves it.
    sent = time.time()
    placed = peer.send("call", {"room": room, "video": False, "invitee": alice.user_id, "lifetime_ms": 60000})
    ring = log.wait_post("the ring notification of aiortc's second call", sent, category="ring")[0]
    t.wait("the ring in Notification Center's delivered list",
           lambda: [n for n in t.delivered() if n.get("identifier") == ring.req], 15)
    alice.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.call.answer/{secrets.token_hex(8)}",
               {"call_id": placed["call_id"], "party_id": "ALICEPHONE", "version": "1",
                "answer": {"type": "answer", "sdp": "v=0\r\n"}})
    left = time.monotonic()
    t.wait("the ring to leave Notification Center after Alice's other device answered",
           lambda: not [n for n in t.delivered() if n.get("identifier") == ring.req], 20)
    t.note(f"answered on Alice's other device: the ring {ring.req} was in Notification Center's delivered list and "
           f"left it {time.monotonic() - left:.1f} s after the answer")



@row("UX99", "A second incoming invitation preserves the first caller's focused Decline", unlocked=True)
def two_ring_decisions(t: Row) -> None:
    from rows_activity_inbox import capture
    server = t.server()
    alice, first, second = [server.register(name) for name in ("alice", "samnorth", "samsouth")]
    peers, rooms = [], []
    app = t.launch(agent=False, attention="attended")
    sign_in(t, app, server, alice)
    for user, place in ((first, "North"), (second, "South")):
        name = "Sam Green, " + place
        user.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname", {"displayname": name})
        peers.append(callpeer.start(t, server, user, auto_answer=False))
        rooms.append(steps.open_room(t, app, alice, user, name))

    def ring(index):
        return peers[index].send("call", {"room": rooms[index], "video": False, "invitee": alice.user_id})["call_id"]

    def mirror(place):
        nodes = app.tree(30)
        for w in nodes:
            if w.get("role") != "AXWindow" or place not in kit.name_of(w): continue
            button = next((n for n in nodes if n["path"].startswith(w["path"] + "/") and
                           n.get("identifier") == "decline"), None)
            if button: return w, button
        return None

    call = ring(0)
    window, button = t.wait("Sam North's incoming call panel", lambda: mirror("North"), 15)
    app.ax("keys", "id=decline", "focus-only", backend=backends.IN_APP)
    capture(app, "north-call-before-second", window_of="role=AXWindow;label=North")
    time.sleep(1)
    other = ring(1)
    t.wait("Sam South's incoming call panel", lambda: mirror("South"), 15)
    capture(app, "north-call-after-second", window_of="role=AXWindow;label=North")
    capture(app, "south-call-after-second", window_of="role=AXWindow;label=South")
    # Send Space to whichever control the first panel still owns. Targeting the button here would refocus it.
    north = "role=AXWindow;label=North"
    focused = json.loads(app.ax("keys", north, "focus-state", backend=backends.IN_APP).stdout)
    t.check(focused["id"] == "decline", "the original window still focuses its own decline control: " + str(focused))
    t.note(app.ax("keys", north, "space", backend=backends.IN_APP).stdout)
    def responses(user, room, identifier):
        return [e for kind in ("reject", "hangup", "answer") for e in callpeer.call_events(user, room, kind)
                if e.get("sender") == alice.user_id and e["content"].get("call_id") == identifier]
    rejected = t.wait("only the first invite is declined", lambda: responses(first, rooms[0], call), 12)
    t.check(rejected[0]["type"] in ("m.call.reject", "m.call.hangup"), "the response to the focused control declined the first call")
    t.check(not responses(second, rooms[1], other) and bool(mirror("South")), "the second caller still rings with its own controls")
    capture(app, "south-call-still-ringing", window_of="role=AXWindow;label=South")
    peers[1].send("hangup", {"reason": "user_hangup"})
