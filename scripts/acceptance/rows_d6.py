"""D6 checks encrypted delivery and sender warnings through Fabric and independent nio peers.

The signed laptop is the control. Its unsigned sibling sends and reads ordinary room messages. The row then
checks that a session-owner mismatch and a previously verified identity change refuse the affected messages.
"""

from __future__ import annotations

import re
import secrets
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

import kit
import nio_peers
import matrix
from rows_b40 import drawn_rows
import steps
from kit import Fail, Row, row


PEERS = kit.REPO / "Tests" / "Peers"
NIO_EXTENSIONS = [PEERS / "EI", PEERS / "sync", Path(__file__).resolve().parent / "nio_d6"]


class NioHost(nio_peers.NioHost):
    """The row's nio peer host (`nio_peers`), every device with the extensions this row loads."""

    def __init__(self, t: Row):
        super().__init__(t, NIO_EXTENSIONS)




NioPeer = nio_peers.NioPeer




def events_of(user: matrix.User, room: str, sender: str) -> List[Dict[str, Any]]:
    """`sender`'s non-state events in `room` as the server holds them, read with `user`'s token, oldest first."""
    found: List[Dict[str, Any]] = []
    token = None
    for _ in range(10):
        path = f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?dir=b&limit=100"
        answer = user.call("GET", path + (f"&from={matrix.quote(token)}" if token else ""))
        chunk = answer.get("chunk", [])
        found += [e for e in chunk if e.get("sender") == sender and "state_key" not in e]
        token = answer.get("end")
        if not chunk or not token:
            break
    return list(reversed(found))




# MARK: What the server publishes


def published(user: matrix.User, of: str) -> Dict[str, Any]:
    """The server's `/keys/query` answer for `of`, read with `user`'s token."""
    return user.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {of: []}})


def cross_signing_key(answer: Dict[str, Any], kind: str, user_id: str) -> Optional[str]:
    """The key id (`ed25519:<public>`) of `user_id`'s `kind` ("master", "user_signing") key in a `/keys/query` answer."""
    keys = (answer.get(f"{kind}_keys") or {}).get(user_id, {}).get("keys", {})
    return next(iter(keys), None)


def master_signers(alice: matrix.User, bob_id: str) -> Dict[str, Any]:
    """The signatures alice's own user holds on bob's published master key, by key id."""
    master = (published(alice, bob_id).get("master_keys") or {}).get(bob_id, {})
    return master.get("signatures", {}).get(alice.user_id, {})


# MARK: The window

ROOM_LIST = "Rooms"
UNVERIFIED_PREVIEW = "sent a message from an unverified device"
DEVICE_SHIELD_WORD = "unverified device"
DEVICE_SHIELD = re.compile(rf"(?:^|, ){DEVICE_SHIELD_WORD}(?:,|$)", re.IGNORECASE)
IDENTITY_SHIELD = "unverified identity"
SENDER_MISMATCH = "Sender could not be confirmed"
VERIFIED_CHANGE = "Verified identity changed"


def label(node: Dict[str, Any]) -> str:
    return " ".join(node.get(k) or "" for k in ("title", "description", "value"))


def room_list_path(tree: List[Dict[str, Any]]) -> Optional[str]:
    return next((n["path"] for n in tree if n.get("description") == ROOM_LIST or n.get("title") == ROOM_LIST), None)


def room_row(app: kit.App, name: str) -> str:
    """The room list row of `name` as VoiceOver reads it (name, counts, preview)."""
    tree = app.tree()
    base = room_list_path(tree)
    rows = [label(n) for n in tree if name in label(n) and n["role"] in ("AXRow", "AXCell")
            and (base is None or n["path"].startswith(base + "/"))]
    return max(rows, key=len, default="")


def conversation_texts(app: kit.App) -> List[str]:
    """Everything the windows show outside the room list (the open conversation, its header and banners)."""
    tree = app.tree()
    base = room_list_path(tree)
    return [label(n) for n in tree if label(n).strip() and not (base and (n["path"] == base or n["path"].startswith(base + "/")))]


def transcript_nodes(app: kit.App, room: Optional[str] = None) -> List[Dict[str, Any]]:
    """The elements inside the open conversation's transcript, in one read. If given, `room` must be open."""
    tree = app.tree()
    conversation = steps.conversation(app, tree)
    if conversation.table is None or (room is not None and not conversation.is_of(room)):
        return []
    return [n for n in tree if n["path"].startswith(conversation.table + "/")]


def message_rows(app: kit.App, text: str) -> List[str]:
    """What Accessibility reads for the elements of the transcript that carry the message `text`: the timeline row and
    anything inside it, as "role: label"."""
    return [f"{n['role']}: {label(n).strip()}" for n in transcript_nodes(app) if text in label(n)]


def refused_rows(app: kit.App, reason: str) -> List[str]:
    """The transcript cells reading this refusal. Room previews and composer warnings are outside it."""
    return [label(n).strip() for n in transcript_nodes(app) if n["role"] == "AXCell" and reason in label(n)]


def show_message_controls(app: kit.App) -> List[str]:
    """Any old disclosure line or Show Message control in the transcript."""
    return [label(n).strip() for n in transcript_nodes(app)
            if "Hidden:" in label(n) or "Show Message" in label(n)
            or any("Show Message" in action for action in n.get("actions") or [])]


def open_room_by_name(t: Row, app: kit.App, name: str) -> None:
    steps.wait_shows_anywhere(t, app, name, timeout=90)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 45, role="AXTextArea", label="Message")


def send(app: kit.App, text: str) -> None:
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")


class Expectations:
    """Checks that do not stop the row: each is noted, and the row fails at the end with every one that did not hold,
    so one run shows all of D6's warnings rather than the first missing one."""

    def __init__(self, t: Row):
        self.t = t
        self.failed: List[str] = []

    def expect(self, condition: bool, evidence: str) -> None:
        if condition:
            self.t.note(evidence)
        else:
            self.failed.append(evidence)
            self.t.note("DID NOT HOLD: " + evidence)

    def settle(self) -> None:
        if self.failed:
            raise Fail(f"{len(self.failed)} of D6's checks did not hold: " + " | ".join(self.failed))


def check_unsigned_message(t: Row, app: kit.App, room: str, room_id: str, event: str, body: str,
                           checks: Expectations) -> None:
    """Requires the spoken warning and the drawn shield on the unsigned phone's own conversation message."""
    spoken = re.compile(rf"(?:^|, ){re.escape(body)}, {DEVICE_SHIELD_WORD}(?:,|$)")

    def marked_rows() -> List[str]:
        cells = [label(n).strip() for n in transcript_nodes(app, room) if n["role"] == "AXCell"]
        return [words for words in cells if spoken.search(words)]

    marked = t.wait("the phone's full message followed by its shield label in the transcript", marked_rows, 30)

    def drawn_shield() -> bool:
        """Whether the main conversation draws the glyph on this exact event."""
        return any(r.get("room") == room_id and not r.get("thread") and r.get("event") == event
                   and r.get("shown") and r.get("text") and body in r.get("label", "")
                   and any(re.match(r"symbol\((?:[\w.]+\.)?exclamationmark(?:Shield|\.shield),", m.get("shape", ""))
                           for m in r.get("marks", []))
                   for r in drawn_rows(app))

    t.wait("the shield glyph drawn on the unsigned phone's message in the conversation", drawn_shield, 30)
    checks.expect(not show_message_controls(app), f"the phone's message draws the shield and reads {marked[:1]}, "
                                                   "with no Hidden line or Show Message control")


def stays_absent(t: Row, present: Callable[[], bool], seconds: float) -> bool:
    """Whether `present()` stays false for `seconds`, read every half second (an absence has no event to wait for)."""
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if present():
            return False
        time.sleep(0.5)
    return not present()


# MARK: Emoji verification through the app's sheet

# The spec's SAS emoji table (client-server API, "SAS method: emoji"), index -> name, written from the spec.
SAS_EMOJI = ["Dog", "Cat", "Lion", "Horse", "Unicorn", "Pig", "Elephant", "Rabbit", "Panda", "Rooster", "Penguin",
             "Turtle", "Fish", "Octopus", "Butterfly", "Flower", "Tree", "Cactus", "Mushroom", "Globe", "Moon", "Cloud",
             "Fire", "Banana", "Apple", "Strawberry", "Corn", "Pizza", "Cake", "Heart", "Smiley", "Robot", "Hat",
             "Glasses", "Spanner", "Santa", "Thumbs Up", "Umbrella", "Hourglass", "Clock", "Gift", "Light Bulb", "Book",
             "Pencil", "Paperclip", "Scissors", "Lock", "Key", "Hammer", "Telephone", "Flag", "Train", "Bicycle",
             "Aeroplane", "Rocket", "Trophy", "Ball", "Guitar", "Trumpet", "Bell", "Anchor", "Headphones", "Folder",
             "Pin"]


def sheet_path(app: kit.App) -> str:
    surface = steps.verification_surface(app.tree())
    return surface["path"] if surface else ""


def sheet_texts(app: kit.App) -> List[str]:
    window = sheet_path(app)
    return [label(n).strip() for n in app.tree() if window and n["path"].startswith(window + "/") and label(n).strip()]


def sheet_shows(app: kit.App, text: str) -> bool:
    return any(text in s for s in sheet_texts(app))


def press_in_sheet(t: Row, app: kit.App, title: str, timeout: float = 45) -> None:
    t.wait(f"the Verify sheet's “{title}” button", lambda: sheet_path(app) and app.find(role="AXButton", exact=title),
           timeout)
    app.press(f"role=AXButton;exact={title}")


def take(t: Row, peer: NioPeer, unread: List[Dict[str, Any]], sender: str, txn: str, kind: str,
         timeout: float = 60) -> Dict[str, Any]:
    """The next `kind` to-device event of flow `txn` from `sender` that bob's device received."""
    def found() -> Optional[Dict[str, Any]]:
        if not any(e["type"] == kind for e in unread):
            unread.extend(e for e in peer.call("ext_ei_verify_drain", timeout_s=0)["events"]
                          if e.get("sender") == sender and e.get("content", {}).get("transaction_id") == txn)
        return next((e for e in unread if e["type"] == kind), None)
    event = t.wait(f"the Mac's {kind} at bob's device", found, timeout, interval=0.5)
    unread.remove(event)
    return event["content"]


def verify_by_emoji(t: Row, app: kit.App, bob: NioPeer, identity: Dict[str, Any], alice: matrix.User, mac: str) -> None:
    """Bob's signed device asks the Mac to verify; the Mac's sheet compares emoji with vodozemac on bob's side and
    both sides exchange MACs over their device and master keys (spec SAS, hkdf-hmac-sha256.v2)."""
    txn = secrets.token_hex(8)
    unread: List[Dict[str, Any]] = []

    def send_event(kind: str, content: Dict[str, Any]) -> None:
        bob.call("ext_ei_verify_send", type=kind, user=alice.user_id, device=mac, content=content)

    send_event("m.key.verification.request", {"from_device": bob.device_id, "transaction_id": txn,
                                              "timestamp": int(time.time() * 1000), "methods": ["m.sas.v1"]})
    t.wait("the Mac's Verify sheet for bob's request", lambda: sheet_shows(app, "wants to verify with you"), 60)
    press_in_sheet(t, app, "Accept")
    ready = take(t, bob, unread, alice.user_id, txn, "m.key.verification.ready")
    t.check("m.sas.v1" in ready.get("methods", []), f"the Mac answered bob's request with m.key.verification.ready "
                                                    f"{ready.get('methods')}")
    press_in_sheet(t, app, "Compare Emoji")
    start = take(t, bob, unread, alice.user_id, txn, "m.key.verification.start")
    # Bob's side speaks this flow itself (vodozemac through the EI driver); nio made a SAS of its own from the start it
    # received and would assert on the Mac's MAC for a flow it never accepted (sas.py, receive_mac_event), so it drops it.
    bob.call("ext_ei_nio_forget", txn=txn)
    own_key = bob.call("ext_ei_sas_create", txn=txn)["key"]
    commitment = bob.call("ext_ei_sas_commitment", txn=txn, start=start)["commitment"]
    send_event("m.key.verification.accept", {
        "transaction_id": txn, "method": "m.sas.v1", "key_agreement_protocol": "curve25519-hkdf-sha256",
        "hash": "sha256", "message_authentication_code": "hkdf-hmac-sha256.v2",
        "short_authentication_string": ["decimal", "emoji"], "commitment": commitment})
    their_key = take(t, bob, unread, alice.user_id, txn, "m.key.verification.key")["key"]
    send_event("m.key.verification.key", {"transaction_id": txn, "key": own_key})
    bob.call("ext_ei_sas_establish", txn=txn, key=their_key)
    codes = bob.call("ext_ei_sas_codes", txn=txn, starter=[alice.user_id, mac, their_key],
                     accepter=[bob.user_id, bob.device_id, own_key])
    names = [SAS_EMOJI[i] for i in codes["emoji"]]
    t.wait("the sheet's emoji", lambda: sheet_shows(app, "Check that these"), 45)
    shown = [s for s in sheet_texts(app) if s.lower() in (n.lower() for n in SAS_EMOJI)]
    t.note(f"the sheet's emoji {shown or sheet_texts(app)[:12]}; vodozemac on bob's side: {names}")
    mac_content = bob.call("ext_ei_sas_mac", txn=txn, sender=[bob.user_id, bob.device_id], receiver=[alice.user_id, mac],
                           keys=[[f"ed25519:{bob.device_id}", identity["device_key"]],
                                 [f"ed25519:{identity['master']}", identity["master"]]])["content"]
    send_event("m.key.verification.mac", mac_content)
    press_in_sheet(t, app, "They Match")
    their_mac = take(t, bob, unread, alice.user_id, txn, "m.key.verification.mac")
    keys = published(alice, alice.user_id)
    alice_master = cross_signing_key(keys, "master", alice.user_id) or ""
    known = {f"ed25519:{mac}": keys.get("device_keys", {}).get(alice.user_id, {}).get(mac, {}).get("keys", {})
             .get(f"ed25519:{mac}"), alice_master: alice_master.partition(":")[2]}
    expected = {k: v for k, v in known.items() if k in their_mac.get("mac", {}) and v}
    checked = bob.call("ext_ei_sas_check_mac", txn=txn, sender=[alice.user_id, mac], receiver=[bob.user_id, bob.device_id],
                       mac=their_mac, expected=expected)
    t.check(bool(checked.get("accepted")) and len(expected) == len(their_mac.get("mac", {})),
            f"vodozemac on bob's side accepts the Mac's SAS MAC over {sorted(their_mac.get('mac', {}))} "
            f"({checked.get('error', 'ok')})")
    send_event("m.key.verification.done", {"transaction_id": txn})
    t.wait("the sheet to say Verified.", lambda: sheet_shows(app, "Verified."), 45)
    press_in_sheet(t, app, "Done")
    t.note("alice verified bob by emoji: the Mac's sheet said “Verified.” after bob's MAC, and bob accepted the Mac's")


# MARK: The row


@row("D6", "Warnings for unverified devices and changed identities", unlocked=True)
def d6(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    host = NioHost(t)
    signed = host.open(bob, device_name="bob's signed laptop")
    identity = signed.call("ext_ei_verify_identity", password=bob.password)
    t.note(f"bob's nio device {signed.device_id} published his cross-signing identity (master {identity['master'][:8]}…) "
           f"and signed itself")
    e = Expectations(t)

    scan = kit.LeakScan(t)
    app = t.launch(agent=False)
    mac = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys and alice's cross-signing identity on the server",
           lambda: steps.keys_uploaded(alice, mac) and cross_signing_key(published(alice, alice.user_id), "user_signing",
                                                                          alice.user_id), 90)
    name = f"Trust room {secrets.token_hex(2)}"
    room = signed.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    alice.join(room)
    open_room_by_name(t, app, name)
    t.wait("bob's laptop (nio) to know the Mac's device",
           lambda: mac in signed.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)

    good = f"from the signed laptop {secrets.token_hex(3)}"
    signed_call = signed.call("send_text", room=room, body=good)
    steps.wait_transcript_shows(t, app, name, good, timeout=90)
    t.wait("the signed laptop's text in the room preview", lambda: good in room_row(app, name), 60)
    rows = message_rows(app, good)
    e.expect(any(IDENTITY_SHIELD in row for row in rows) and not any(DEVICE_SHIELD.search(row) for row in rows),
             "the signed laptop's message shows with the explanation that this account has not verified its owner")

    # Alice verifies bob; a send to verified, unchanged bob goes out (the good case of the identity warning).
    verify_by_emoji(t, app, signed, identity, alice, mac)
    usk = cross_signing_key(published(alice, alice.user_id), "user_signing", alice.user_id)
    try:
        t.wait("alice's user-signing signature on bob's master key on the server",
               lambda: usk in master_signers(alice, bob.user_id), 60)
        e.expect(True, f"the server lists bob's master key signed by alice's user-signing key {usk}")
    except Fail as failure:
        e.expect(False, f"the server never lists alice's user-signing signature on bob's master key ({failure})")
    after_verify = f"to verified bob {secrets.token_hex(3)}"
    send(app, after_verify)
    got = signed.wait_message(t, room, lambda m: m.get("body") == after_verify and m.get("decrypted"),
                              "bob's laptop (nio) to decrypt the Mac's message to verified bob", timeout=90)
    e.expect(not any("paused this message" in row for row in message_rows(app, after_verify)),
             f"the verified laptop decrypted {got.get('event_id')} without a send hold")

    unsigned = host.open(bob, device_name="unsigned test phone")
    t.wait("the unsigned phone to know the Mac's device",
           lambda: mac in unsigned.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)
    t.wait("the unsigned phone to have the room", lambda: (unsigned.sync() or True)
           and room in unsigned.call("joined_rooms").get("rooms", []), 60)
    phone_text = f"from the unsigned phone {secrets.token_hex(3)}"
    phone_event = unsigned.call("send_text", room=room, body=phone_text)["event_id"]
    steps.wait_transcript_shows(t, app, name, phone_text, timeout=90)
    t.wait("the unsigned phone's text in the room preview", lambda: phone_text in room_row(app, name), 30)
    check_unsigned_message(t, app, name, room, phone_event, phone_text, e)
    e.expect(UNVERIFIED_PREVIEW not in room_row(app, name), "the room preview shows the phone's message text")

    probe = f"to the unsigned phone {secrets.token_hex(3)}"
    send(app, probe)
    opened = unsigned.wait_message(t, room, lambda message: message.get("body") == probe and message.get("decrypted"),
                                   "the unsigned phone to decrypt the Mac's message", timeout=90)
    e.expect(not any(notice.get("code") == "m.unverified" for notice in unsigned.withheld(room)),
             f"the unsigned phone decrypted {opened.get('event_id')} with no unverified-device withholding notice")

    # A second test member presents the signed laptop's known encrypted fixture under its own sender ID.
    other = server.register("probe")
    bob.invite(room, other.user_id)
    other.join(room)
    original = t.wait("the signed laptop's encrypted fixture on the server",
                      lambda: next((event for event in events_of(bob, room, bob.user_id)
                                    if event["event_id"] == signed_call["event_id"]
                                    and event["type"] == "m.room.encrypted"), None), 30)
    refused_before = len(refused_rows(app, SENDER_MISMATCH))
    path = f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.encrypted/{secrets.token_hex(8)}"
    mismatch = other.call("PUT", path, original["content"])["event_id"]
    t.wait("the owner mismatch refusal in the transcript",
           lambda: len(refused_rows(app, SENDER_MISMATCH)) > refused_before, 60)
    e.expect(any(other.localpart in row for row in refused_rows(app, SENDER_MISMATCH)),
             f"the mismatched session owner on {mismatch} shows “{SENDER_MISMATCH}” for the second test member")
    e.expect(not any(other.localpart in row for row in message_rows(app, good)),
             "the second test member's row never displays the signed laptop's plaintext")

    # Bob resets his identity; the next send must be held and the new identity not trusted.
    before = {ev["event_id"] for ev in events_of(bob, room, alice.user_id)}
    reset = signed.call("ext_ei_verify_identity", password=bob.password)
    t.check(f"ed25519:{reset['master']}" == cross_signing_key(published(alice, bob.user_id), "master", bob.user_id)
            and reset["master"] != identity["master"],
            f"bob reset his cross-signing identity: the server now publishes master {reset['master'][:8]}… "
            f"in place of {identity['master'][:8]}…")
    t.wait("the earlier message to be refused after the verified identity change",
           lambda: refused_rows(app, VERIFIED_CHANGE) and not message_rows(app, good), 60)
    changed_before = len(refused_rows(app, VERIFIED_CHANGE))
    marker = f"after the verified identity change {secrets.token_hex(3)}"
    signed.call("send_text", room=room, body=marker)
    t.wait("a new verified identity refusal in the transcript",
           lambda: len(refused_rows(app, VERIFIED_CHANGE)) > changed_before, 60)
    e.expect(not message_rows(app, marker), f"the new message shows “{VERIFIED_CHANGE}” and hides its text")
    risky = f"to the changed identity {secrets.token_hex(3)}"
    send(app, risky)
    warning = t.wait("the Mac's outgoing message to say the identity changed",
                     lambda: [row for row in message_rows(app, risky) if "identity changed" in row.lower()], 60)
    t.note(f"the outgoing message is held with the identity change explanation: {warning[0]}")
    leaked = not stays_absent(t, lambda: bool({ev["event_id"] for ev in events_of(bob, room, alice.user_id)} - before), 10)
    signed.sync()
    decrypted = [m for m in signed.messages(room) if m.get("body") == risky]
    e.expect(not leaked and not decrypted,
             f"nothing left the Mac to bob's changed identity: no new event from alice on the server within 10 s of "
             f"the hold, and bob's laptop holds no copy of “{risky}”")
    signers = master_signers(alice, bob.user_id)
    e.expect(usk not in signers, f"the Mac did not silently trust bob's new identity: alice's user-signing key has not "
                                 f"signed his new master key (signatures {sorted(signers)})")

    leaks = scan.leaks([good, after_verify, probe, phone_text, marker, risky, alice.password])
    e.expect(not leaks, "the app's unified log since launch holds no message text and no password"
             + (f": LEAKED {leaks[:3]}" if leaks else ""))
    e.settle()
