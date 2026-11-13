"""G. Calls, against the aiortc call peer (`callpeer.py`) over the row's own tuwunel.

The bundle is a `--suite gui` copy: its calls use the silent audio device (a synthetic tone in place of the microphone,
received audio decoded and dropped), no camera, no screen capture, and its notifications carry no sound, so no row
touches a real device, makes a sound or raises a permission prompt. The runner never activates the app, so the ring
mirror (shown only while Fabric is the active app, DESIGN.md 3.25.3) never appears: a received call is answered with
the conversation header's Join, which is the same action, and its ring is checked where the system delivered it."""

from __future__ import annotations

import secrets
import socket
import struct
import threading
import time
from typing import List, Optional

import callpeer
import kit
import matrix
import steps
from kit import Row, row


def call_room(t: Row, app: kit.App, alice: matrix.User, bob: matrix.User) -> str:
    """Bob's one-to-one room with Alice, opened in the window."""
    return steps.open_room(t, app, alice, bob, f"Call room {secrets.token_hex(2)}")


def place_from_header(t: Row, app: kit.App) -> None:
    """Presses the conversation header's call button, as a person starts a voice call."""
    app.wait_for("the header's call button", 20, role="AXButton", label="Start Voice Call with")
    app.press("role=AXButton;label=Start Voice Call with")


def account_of(t: Row) -> str:
    return t.wait("the account's store", t.stores, 15)[0].parent.name


@row("G1", "Voice call placed, received with ring and notification, answered, ended", notifications=True, unlocked=True)
def g1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    peer = callpeer.start(t, server, bob, auto_answer=True)
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    room = call_room(t, app, alice, bob)
    account = account_of(t)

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
    app.press("role=AXButton;id=hangUp")
    ended = callpeer.wait_phase(t, peer, "ended", 15, call_id)
    hangups = [e for e in callpeer.call_events(bob, room, "hangup") if e["content"].get("call_id") == call_id]
    t.check(bool(hangups) and hangups[0]["sender"] == alice.user_id,
            f"Leave Call in the call window sent m.call.hangup ({hangups[0]['content'].get('reason') if hangups else '-'}); "
            f"aiortc's call ended as {ended.get('end_reason')}")

    # Received: aiortc calls, the system delivers the ring notification, Join in the header answers, aiortc hangs up.
    watch = t.watch_log(f'process == "usernoted" AND eventMessage BEGINSWITH "Delivering <NotificationRecord app:\\"{kit.NOTIFYING}\\""')
    placed = peer.send("call", {"room": room, "video": False, "invitee": alice.user_id})
    incoming = placed["call_id"]
    sent = time.time()
    ours = f'req:"fab1.{account}.'
    entry = t.wait("the system to deliver the ring notification",
                   lambda: watch.matching(lambda e: ours in e["eventMessage"] and 'category:"ring"' in e["eventMessage"]), 15)[0]
    t.note(f"Notification Center delivered the ring (category ring, no sound in a suite bundle) of aiortc's call "
           f"{incoming} about {time.time() - sent:.1f} s after it was placed")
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
    took = steps.wait_shows(t, app, "The other person ended the call", 15)
    t.note(f"aiortc hung up; the call window said “The other person ended the call” {took:.1f} s later")


@row("G3", "Answered elsewhere stops the ring; both sides calling at once", notifications=True, unlocked=True)
def g3(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    peer = callpeer.start(t, server, bob, auto_answer=False)
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    room = call_room(t, app, alice, bob)
    account = account_of(t)

    # Answered on another device: Alice's own registration device answers; the ring here stops and nothing is sent.
    watch = t.watch_log(f'process == "usernoted" AND eventMessage CONTAINS "{account[:16]}"')
    placed = peer.send("call", {"room": room, "video": False, "invitee": alice.user_id})
    incoming = placed["call_id"]
    t.wait("the ring notification", lambda: watch.matching(lambda e: 'category:"ring"' in e["eventMessage"]), 15)
    app.wait_for("the header's Join", 15, role="AXButton", exact="Join")
    alice.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.call.answer/{secrets.token_hex(8)}",
               {"call_id": incoming, "party_id": "ALICEPHONE", "version": "1", "answer": {"type": "answer", "sdp": "v=0\r\n"}})
    t.wait("the header's Join to go", lambda: app.find(role="AXButton", exact="Join") is None, 15)
    time.sleep(2)
    fabric_answers = [e for e in callpeer.call_events(bob, room, "answer")
                      if e["content"].get("call_id") == incoming and e["content"].get("party_id") != "ALICEPHONE"]
    t.check(not fabric_answers and app.find(role="AXButton", label="hangUp") is None,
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
    NONCE) and records the USERNAME of each authenticated retry, which is the credential WebRTC was handed."""

    def __init__(self, port: int):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(("127.0.0.1", port))
        self.sock.settimeout(0.5)
        self.usernames: List[str] = []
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
            attributes = self._encode(0x0009, struct.pack("!HBB", 0, 4, 1) + b"Unauthorized")
            attributes += self._encode(0x0014, b"fabric")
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

    @staticmethod
    def _encode(kind: int, value: bytes) -> bytes:
        return struct.pack("!HH", kind, len(value)) + value + b"\x00" * (-len(value) % 4)

    def stop(self) -> None:
        self.running = False
        self.sock.close()


@row("G4", "TURN servers from the homeserver", unlocked=True)
def g4(t: Row) -> None:
    port = t.instance.port_base + 9
    stub = TurnStub(port)
    t.cleanups.append(stub.stop)
    server = t.server(extra=[f'turn_uris = ["turn:127.0.0.1:{port}?transport=udp"]', 'turn_secret = "acceptance-turn"',
                             "turn_ttl = 86400"])
    alice, bob = server.register("alice"), server.register("bob")
    issued = alice.call("GET", "/_matrix/client/v3/voip/turnServer")
    peer = callpeer.start(t, server, bob, auto_answer=True)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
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
    callpeer.wait_phase(t, peer, "connected", 30)
    app.press("role=AXButton;id=hangUp")


@row("G5", "Keypad tones reach the other side", unlocked=True)
def g5(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    peer = callpeer.start(t, server, bob, auto_answer=True, accept_tones=True)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    call_room(t, app, alice, bob)
    place_from_header(t, app)
    call = callpeer.wait_phase(t, peer, "connected", 30)
    t.wait("aiortc to hear Fabric", lambda: peer.matching("audio_heard"), 30)
    # More pops its menu up in a menu-tracking loop, so the press is answered with kAXErrorCannotComplete although it
    # opened the menu; the menu item found next is the check.
    app.ax("press", "role=AXButton;id=more", check=False)
    app.wait_for("Show Keypad in the more menu", 10, role="AXMenuItem", exact="Show Keypad")
    app.press("role=AXMenuItem;exact=Show Keypad")
    app.wait_for("the keypad", 10, role="AXGroup", label="keypad")
    for key in "1#5":
        app.press(f"role=AXButton;id=keypad.{key}")
    tones = peer.send("expect_tones", {"count": 3, "call_id": call["call_id"]}, timeout=20)["tones"]
    t.check(tones == "1#5", f"the keypad's 1, # and 5 reached aiortc's own RFC 4733 reader as “{tones}”")
    app.press("role=AXButton;id=hangUp")
