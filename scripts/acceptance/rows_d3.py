"""D3: verify a person by emoji (SAS) in both directions, a mismatch that must leave no trust, and what QR verification
offers without a camera or a screenshot, against matrix-nio peers whose SAS is computed by vodozemac.

The other people are matrix-nio devices (Tests/Peers/nio) with the EI extension (Tests/Peers/EI): it publishes each
peer's cross-signing identity and computes the SAS (vodozemac `Sas`, the spec's HKDF info strings) and the MACs. The
verification messages themselves are sent by nio: in the direct chat (`m.reference` to the request, encrypted by nio's
Megolm) or to-device, whichever transport the app uses. The emoji names are nio's own table (`nio.crypto.Sas.emoji`).
The signatures are read from the server (`POST /keys/query`) and judged by vodozemac (Tests/Peers/EI/vodo_oracle.py).
Nothing here shares code with Fabric.

The peer helper (`NioHost`, `NioPeer`) is the D1 helper's (rows_d1_d2.py), copied as the brief asks.
"""

from __future__ import annotations

import base64
import json
import os
import re
import secrets
import subprocess
import threading
import time
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row

# MARK: matrix-nio peers (copied from rows_d1_d2.py)

PEERS = kit.REPO / "Tests" / "Peers"
NIO_EXTENSIONS = [PEERS / "EI", PEERS / "sync"]
NIO_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"


class NioHost:
    """One nio peer host process for the row; every peer of the row lives on it. It stops with the row: it adds itself
    to the row's watches, which `Row.clean` stops. Every request is bounded: one that never answers fails the row."""

    def __init__(self, t: Row):
        if not NIO_PYTHON.exists():
            raise kit.SetupError(f"the tools' Python environment is missing ({NIO_PYTHON}); link .tools first")
        self.t = t
        self.log_path = t.folder / "nio-host.stderr.log"
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", TMPDIR=str(t.folder) + "/")
        self.process = subprocess.Popen([str(NIO_PYTHON), str(PEERS / "nio" / "peer_host.py")], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=open(self.log_path, "w"), text=True, env=env,
                                        cwd=str(t.folder), start_new_session=True)
        self.answers: Dict[int, Dict[str, Any]] = {}
        self.events: List[Dict[str, Any]] = []
        self.lock = threading.Condition()
        self.next_id = 0
        self.count = 0
        threading.Thread(target=self._read, daemon=True).start()
        t.watches.append(self)

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            try:
                message = json.loads(line)
            except json.JSONDecodeError:
                continue
            with self.lock:
                if "event" in message:
                    self.events.append(message)
                else:
                    self.answers[message.get("id")] = message
                self.lock.notify_all()

    def request(self, message: Dict[str, Any], timeout: float) -> Dict[str, Any]:
        with self.lock:
            self.next_id += 1
            identifier = self.next_id
        message["id"] = identifier
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()
        deadline = time.monotonic() + timeout
        with self.lock:
            while identifier not in self.answers:
                left = deadline - time.monotonic()
                if left <= 0 or self.process.poll() is not None:
                    tail = self.log_path.read_text()[-600:] if self.log_path.exists() else ""
                    raise Fail(f"nio {message.get('cmd')} did not answer within {timeout:g} s: {tail}")
                self.lock.wait(min(left, 0.5))
            answer = self.answers.pop(identifier)
        if not answer.get("ok"):
            raise Fail(f"nio {message.get('cmd')} failed: {answer.get('error')}")
        return answer.get("result") or {}

    def open(self, user: matrix.User, device_name: str = "nio peer") -> "NioPeer":
        """A nio peer signed in with `user`'s password as a new device of its own, its keys uploaded."""
        self.count += 1
        peer = NioPeer(self, f"p{self.count}", user)
        self.request({"peer": peer.name, "cmd": "open_peer",
                      "args": {"extensions": [str(e) for e in NIO_EXTENSIONS]}}, 60)
        peer.device_id = peer.call("login", homeserver=user.base, user_id=user.user_id, password=user.password,
                                   device_name=device_name)["device_id"]
        peer.sync()
        peer.call("ext_ei_verify_drain")  # the EI driver captures to-device events from its first call on
        return peer

    def stop(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
                self.process.wait(5)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()


class NioPeer:
    """One nio device. Its sync is driven by the row (`sync`), never by nio's own loop, because the EI extension syncs
    by itself and two syncs of one client corrupt it."""

    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host, self.name, self.user, self.user_id = host, name, user, user.user_id
        self.device_id = ""

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.host.request({"peer": self.name, "cmd": command, "args": args}, timeout)

    def sync(self) -> None:
        self.call("sync_once", timeout_ms=0)

    def events(self) -> List[Tuple[int, Dict[str, Any]]]:
        """Every event this peer's syncs delivered, with its index in the host's list."""
        with self.host.lock:
            return [(i, e) for i, e in enumerate(self.host.events) if e.get("peer") == self.name]


# MARK: Independent oracles


class Oracle:
    """vodozemac through Tests/Peers/EI/vodo_oracle.py (JSON lines, one request at a time)."""

    def __init__(self, t: Row):
        self.log_path = t.folder / "vodo-oracle.stderr.log"
        self.process = subprocess.Popen([str(NIO_PYTHON), "-I", str(PEERS / "EI" / "vodo_oracle.py")],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=open(self.log_path, "w"), text=True, cwd=str(t.folder),
                                        start_new_session=True)
        self.next_id = 0
        t.watches.append(self)

    def call(self, command: str, **args: Any) -> Dict[str, Any]:
        self.next_id += 1
        assert self.process.stdin is not None and self.process.stdout is not None
        self.process.stdin.write(json.dumps({"id": self.next_id, "cmd": command, "args": args}) + "\n")
        self.process.stdin.flush()
        line = self.process.stdout.readline()
        if not line:
            raise Fail(f"vodo_oracle {command} gave no answer: {self.log_path.read_text()[-400:]}")
        answer = json.loads(line)
        if not answer.get("ok"):
            raise Fail(f"vodo_oracle {command} failed: {answer.get('error')}")
        return answer["result"]

    def stop(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
                self.process.wait(5)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()


def nio_emoji_table() -> List[Tuple[str, str]]:
    """matrix-nio's SAS emoji table (index -> (emoji, English name)): the third-party oracle the sheet is read against."""
    out = kit.run([str(NIO_PYTHON), "-I", "-c", "import json, nio; print(json.dumps(nio.crypto.Sas.emoji))"],
                  timeout=60).stdout
    table = [tuple(pair) for pair in json.loads(out)]
    if len(table) != 64:
        raise kit.SetupError(f"nio's SAS emoji table has {len(table)} entries, not 64")
    return table  # type: ignore[return-value]


def canonical(obj: Dict[str, Any]) -> bytes:
    return json.dumps({k: v for k, v in obj.items() if k not in ("signatures", "unsigned")}, ensure_ascii=False,
                      separators=(",", ":"), sort_keys=True).encode("utf-8")


def keys_of(viewer: matrix.User, user_id: str) -> Dict[str, Any]:
    return viewer.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {user_id: []}})


def cross_signing(viewer: matrix.User, user_id: str) -> Dict[str, Any]:
    """`user_id`'s published master, self-signing and user-signing key objects and public keys, as `viewer` sees
    them (a user's own user-signing key is only served to that user)."""
    answer = keys_of(viewer, user_id)
    found: Dict[str, Any] = {"answer": answer}
    for usage, field in (("master", "master_keys"), ("self_signing", "self_signing_keys"),
                         ("user_signing", "user_signing_keys")):
        obj = (answer.get(field) or {}).get(user_id)
        found[usage] = obj
        found[usage + "_key"] = next(iter((obj or {}).get("keys", {}).values()), None)
    return found


def signed_by(oracle: Oracle, obj: Optional[Dict[str, Any]], signer: str, public: Optional[str]) -> str:
    """'valid', 'invalid' or 'absent': whether `obj` carries a signature by `signer`'s Ed25519 key `public` that
    vodozemac accepts."""
    if not obj or not public:
        return "absent"
    signature = obj.get("signatures", {}).get(signer, {}).get(f"ed25519:{public}")
    if not signature:
        return "absent"
    message = base64.b64encode(canonical(obj)).decode().rstrip("=")
    answer = oracle.call("ed25519_verify", key=public, signature=signature, message=message)
    return "valid" if answer.get("accepted") else "invalid"


# MARK: The verification sheet (a sheet titled "Verify" on the main window; a window of its own before develop 9d9d0b389)

SHEET_TITLE = "Verify"
EMOJI_SENTENCE = "Check that these symbols are the same"
QR_LABEL = "QR code to scan with the other device"
CAMERA_PROBLEM = "The camera cannot be used."


def sheet_nodes(app: kit.App) -> List[Dict[str, Any]]:
    tree = app.tree()
    window = steps.verification_surface(tree)
    if window is None:
        return []
    return [n for n in tree if n["path"].startswith(window["path"] + "/")]


def sheet_texts(nodes: List[Dict[str, Any]]) -> List[str]:
    return [n.get("value") or n.get("title") or n.get("description") for n in nodes
            if n["role"] == "AXStaticText" and (n.get("value") or n.get("title") or n.get("description"))]


def sheet_says(app: kit.App, text: str) -> Optional[List[str]]:
    texts = sheet_texts(sheet_nodes(app))
    return texts if any(text in s for s in texts) else None


def sheet_button(nodes: List[Dict[str, Any]], title: str) -> Optional[Dict[str, Any]]:
    return next((n for n in nodes if n["role"] == "AXButton" and title in (n.get("title"), n.get("description"))
                 and n.get("enabled", True)), None)


def press_in_sheet(t: Row, app: kit.App, title: str, timeout: float = 60) -> None:
    """Presses the sheet's enabled button `title` (by its path, so a button of the same name in the main window is
    never pressed)."""
    def press() -> bool:
        button = sheet_button(sheet_nodes(app), title)
        if button is None:
            return False
        return app.ax("press", f"path={button['path']};role=AXButton;exact={title}", check=False).returncode == 0
    t.wait(f"the sheet's “{title}” button to be pressed", press, timeout, interval=0.5)


def sheet_emoji(app: kit.App, table: List[Tuple[str, str]]) -> Optional[Tuple[List[str], List[str]]]:
    """The emoji the sheet shows after its comparison sentence, in order, and the seven names it shows with them
    (whatever their language), once all seven of each are there."""
    texts = sheet_texts(sheet_nodes(app))
    start = next((i for i, s in enumerate(texts) if EMOJI_SENTENCE in s), None)
    if start is None:
        return None
    glyphs = {plain(e) for e, _ in table}
    after = [bare(s) for s in texts[start + 1:]]
    emoji = [s for s in after if plain(s) in glyphs]
    names = [s for s in after if plain(s) not in glyphs and s != SHEET_TITLE][:7]
    return (emoji, names) if len(emoji) == 7 and len(names) == 7 else None


def close_sheet(t: Row, app: kit.App) -> None:
    """Ends whatever the Verify window shows (They Don't Match or Cancel, then Done) until it is gone, so the next
    flow gets a sheet (the app shows one at a time)."""
    def step() -> bool:
        nodes = sheet_nodes(app)
        if not nodes:
            return True
        for title in ("They Don't Match", "Cancel", "Done"):
            button = sheet_button(nodes, title)
            if button:
                app.ax("press", f"path={button['path']};role=AXButton;exact={title}", check=False)
                break
        return False
    t.wait("the Verify window to close", step, 90, interval=1.0)


def plain(emoji: str) -> str:
    return emoji.replace("️", "")


# MARK: The app's side: direct chats, Details' Verify row, the person's profile


def accept_direct_chat(t: Row, app: kit.App, me: matrix.User, peer: NioPeer, name: str) -> str:
    """`peer` creates an encrypted direct chat `name` with `me`; the window accepts it and opens it."""
    room = peer.call("create_room", name=name, invite=[me.user_id], is_direct=True, encrypted=True)["room_id"]
    steps.wait_shows_anywhere(t, app, name, timeout=90)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the Accept button of “{name}”", 60, role="AXButton", exact="Accept")
    app.press("role=AXButton;exact=Accept")
    t.wait(f"{me.user_id} to join “{name}” on the server", lambda: peer.user.call(
        "GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.member/{matrix.quote(me.user_id)}"
    ).get("membership") == "join", 60)
    app.wait_for(f"the composer of “{name}”", 60, role="AXTextArea", label="Message")
    return room


def open_chat(t: Row, app: kit.App, name: str) -> None:
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 60, role="AXTextArea", label="Message")


MARKS = dict.fromkeys(map(ord, "\u2068\u2069\u200e\u200f\u2066\u2067"))


def bare(text: Optional[str]) -> str:
    """`text` without the invisible direction marks the app wraps names and numbers in."""
    return (text or "").translate(MARKS)


def labels_of(node: Dict[str, Any]) -> List[str]:
    return [bare(node.get(k)) for k in ("title", "description", "value") if node.get(k)]


def verify_row(app: kit.App) -> Optional[Dict[str, Any]]:
    """The Details card's action row “Verify <name>…” (a button with a fixed target), outside the Verify window."""
    sheet = {n["path"] for n in sheet_nodes(app)}
    return next((n for n in app.tree() if n["role"] == "AXButton" and n["path"] not in sheet
                 and any(l.startswith("Verify ") and l.endswith("…") for l in labels_of(n))), None)


def open_details(t: Row, app: kit.App, name: str) -> None:
    """Opens the shown conversation's Details by pressing the header's title (a button labelled with the conversation's
    name and a fixed target; View > Show Details is dropped by a test copy that is never frontmost)."""
    def press() -> bool:
        title = next((n for n in app.tree() if n["role"] == "AXButton" and name in labels_of(n)), None)
        return bool(title) and app.ax("press", f"path={title['path']};role=AXButton", check=False).returncode == 0
    t.wait(f"the header title of “{name}” to be pressed", press, 60, interval=0.5)


def press_verify(t: Row, app: kit.App, name: str) -> str:
    """Details > “Verify <person>…” of the shown direct chat `name`; returns the row's label."""
    if verify_row(app) is None:
        open_details(t, app, name)
    row_node = t.wait(f"the Details row “Verify …” of “{name}”", lambda: verify_row(app), 60)
    label = next(l for l in labels_of(row_node) if l.startswith("Verify "))
    app.ax("press", f"path={row_node['path']};role=AXButton")
    return label


def profile_label(app: kit.App, user_id: str) -> Optional[str]:
    """The accessibility label of the person profile that names `user_id` (ProfileViews: "name[, Verified], id, …")."""
    tree = app.tree()
    found = [text for node in tree for text in labels_of(node)
             if user_id in [part.strip() for part in text.split(",")] and len(text.split(",")) > 1
             and node["role"] != "AXCell"]
    if found:
        return max(found, key=lambda text: len(text.split(",")))
    # The profile is no element of its own: its name, user ID and marks are texts of one group in the Details pane.
    anchor = next((n for n in tree if n["role"] == "AXStaticText" and user_id in labels_of(n)), None)
    if anchor is None:
        return None
    group = anchor["path"].rsplit("/", 1)[0] + "/"
    return ", ".join(l for n in tree if n["path"].startswith(group) and n["path"].count("/") == group.count("/")
                     and n["role"] in ("AXStaticText", "AXImage", "AXButton") for l in labels_of(n))


def person_shown_verified(t: Row, app: kit.App, name: str, user_id: str) -> Tuple[bool, str]:
    """Opens the direct chat `name` and its Details, and reads whether the person's profile says Verified."""
    open_chat(t, app, name)
    if profile_label(app, user_id) is None:
        open_details(t, app, name)
    label = t.wait(f"the details of “{name}” to show {user_id}'s profile", lambda: profile_label(app, user_id), 60)
    return "Verified" in [part.strip() for part in label.split(",")], label


# MARK: The other person's side of a flow, spoken by nio and computed by vodozemac

ROOM_KINDS = ("room_message", "room_event")


class PeerFlow:
    """One verification flow as the peer sees it: in the direct chat (`room`, every message a reference to the request
    event) or to-device (`transaction_id`), with the app user's device `app_device`."""

    def __init__(self, t: Row, peer: NioPeer, app_user: matrix.User, app_device: str, room: Optional[str],
                 flow_id: str, consumed: Optional[set] = None):
        self.t, self.peer, self.app_user, self.app_device = t, peer, app_user, app_device
        self.room, self.id = room, flow_id
        self.consumed: set = consumed if consumed is not None else set()

    @property
    def transport(self) -> str:
        return "in the direct chat" if self.room else "to-device"

    def send(self, kind: str, content: Dict[str, Any]) -> None:
        content = dict(content)
        if self.room:
            content["m.relates_to"] = {"rel_type": "m.reference", "event_id": self.id}
            self.peer.call("send_event", room=self.room, type=kind, content=content)
        else:
            content["transaction_id"] = self.id
            self.peer.call("send_to_device", user_id=self.app_user.user_id, device_id=self.app_device, type=kind,
                           content=content)

    def _match(self, event: Dict[str, Any], kind: str) -> Optional[Dict[str, Any]]:
        data = event.get("data", {})
        if self.room:
            source = data.get("source") or {}
            content = source.get("content") or {}
            if (event["event"] in ROOM_KINDS and data.get("room_id") == self.room
                    and data.get("sender") == self.app_user.user_id and source.get("type") == kind
                    and (content.get("m.relates_to") or {}).get("event_id") == self.id):
                return content
            return None
        content = data.get("content") or {}
        if (event["event"] == "to_device" and data.get("event_type") == kind
                and data.get("sender") == self.app_user.user_id and content.get("transaction_id") == self.id):
            return content
        return None

    def unread(self, kind: str) -> List[Dict[str, Any]]:
        found = []
        for index, event in self.peer.events():
            if index not in self.consumed:
                content = self._match(event, kind)
                if content is not None:
                    found.append((index, content))
        return found

    def take(self, kind: str, timeout: float = 120) -> Dict[str, Any]:
        def found() -> Optional[Tuple[int, Dict[str, Any]]]:
            hits = self.unread(kind)
            if not hits:
                self.peer.sync()
                hits = self.unread(kind)
            return hits[0] if hits else None
        index, content = self.t.wait(f"the app's {kind} ({self.transport}) at {self.peer.user_id}'s nio", found,
                                     timeout, interval=0.5)
        self.consumed.add(index)
        return content

    def kinds_seen(self) -> List[str]:
        """The flow's message types from the app that no step took yet (after one more sync)."""
        self.peer.sync()
        kinds = ("m.key.verification.cancel", "m.key.verification.mac", "m.key.verification.done",
                 "m.key.verification.key", "m.key.verification.accept", "m.key.verification.start",
                 "m.key.verification.ready")
        return [k for k in kinds for _ in self.unread(k)]


def undecryptable_from(peer: NioPeer, room: str, sender: str) -> List[str]:
    return [e["data"].get("event_id") for _, e in peer.events() if e["event"] == "undecryptable"
            and e["data"].get("room_id") == room and e["data"].get("sender") == sender]


def find_app_request(t: Row, peer: NioPeer, app_user: matrix.User, app_device: str, room: str,
                     timeout: float = 120) -> Tuple[PeerFlow, Dict[str, Any]]:
    """The app's verification request at `peer`: an `m.key.verification.request` message in a room (the direct chat
    `room`, or a new one the app creates and invites the peer to, which the peer joins), or a to-device
    `m.key.verification.request`. Returns the flow and the request's content."""
    joined: set = {room}

    def found() -> Optional[Tuple[int, Dict[str, Any], Optional[str], str]]:
        for _ in range(2):
            for index, event in peer.events():
                data = event.get("data", {})
                if (event["event"] == "invite" and data.get("room_id") not in joined
                        and data.get("sender") == app_user.user_id):
                    joined.add(data["room_id"])
                    peer.call("join", room=data["room_id"])
                if event["event"] in ROOM_KINDS and data.get("room_id") in joined and data.get("sender") == app_user.user_id:
                    content = (data.get("source") or {}).get("content") or {}
                    if content.get("msgtype") == "m.key.verification.request":
                        return index, content, data["room_id"], data.get("event_id")
                if (event["event"] == "to_device" and data.get("sender") == app_user.user_id
                        and data.get("event_type") == "m.key.verification.request"):
                    content = data.get("content") or {}
                    return index, content, None, content.get("transaction_id")
            peer.sync()
        return None
    index, content, in_room, flow_id = t.wait(f"the app's verification request at {peer.user_id}'s nio", found,
                                             timeout, interval=0.5)
    flow = PeerFlow(t, peer, app_user, app_device, in_room, flow_id, {index})
    return flow, content


SAS_START = {"method": "m.sas.v1", "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"],
             "message_authentication_codes": ["hkdf-hmac-sha256.v2"],
             "short_authentication_string": ["decimal", "emoji"]}
METHODS = ["m.sas.v1", "m.qr_code.show.v1", "m.qr_code.scan.v1", "m.reciprocate.v1"]


class Person:
    """One other person: a nio device with a published cross-signing identity, and their direct chat with the app."""

    def __init__(self, t: Row, host: NioHost, server: kit.Server, localpart: str):
        self.user = server.register(localpart)
        self.peer = host.open(self.user, device_name=f"{localpart}'s phone")
        self.identity = self.peer.call("ext_ei_verify_identity", password=self.user.password, timeout=90)
        self.name = ""
        self.room = ""


def run_sas(t: Row, app: kit.App, me: matrix.User, mac: str, person: Person, starter: str, outcome: str,
            table: List[Tuple[str, str]], alice_keys: Dict[str, Any], qr_report: Optional[List[str]] = None) -> Dict[str, Any]:
    """One SAS between the app (alice's Mac `mac`) and `person`, started by `starter` ("app" or "peer"), ending with
    the user pressing They Match (`outcome` "match") or They Don't Match ("mismatch"). Returns what was seen."""
    peer, other = person.peer, person.user
    seen: Dict[str, Any] = {}
    if starter == "app":
        open_chat(t, app, person.name)
        seen["menu"] = press_verify(t, app, person.name)
        t.note(f"{person.name}: pressed Details > “{seen['menu']}”")
        flow, request = find_app_request(t, peer, me, mac, person.room)
        t.check(request.get("from_device") == mac and "m.sas.v1" in request.get("methods", []),
                f"{person.name}: Details > “{seen['menu']}” sent m.key.verification.request {flow.transport} "
                f"(flow {flow.id[:14]}…) from the Mac {mac} offering {request.get('methods')}"
                + (f", to {request.get('to')}" if flow.room else ""))
        if flow.room and flow.room != person.room:
            t.note(f"{person.name}: the request went to a NEW room {flow.room}, not to the direct chat {person.room} "
                   f"the window had accepted")
        if flow.room:
            held = next((e for e in steps_events_of(other, flow.room, me.user_id) if e.get("event_id") == flow.id), {})
            t.check(held.get("type") == "m.room.encrypted",
                    f"{person.name}: the server holds the request {flow.id[:14]}… as {held.get('type')}")
        flow.send("m.key.verification.ready", {"from_device": peer.device_id, "methods": METHODS})
        t.wait(f"{person.name}: the sheet's method choice", lambda: sheet_says(app, "Choose how to verify"), 90)
        if qr_report is not None:
            look_at_qr(t, app, qr_report)
        press_in_sheet(t, app, "Compare Emoji")
        start = flow.take("m.key.verification.start")
        t.check(start.get("method") == "m.sas.v1" and "emoji" in start.get("short_authentication_string", [])
                and start.get("from_device") == mac,
                f"{person.name}: Compare Emoji sent m.key.verification.start m.sas.v1 offering "
                f"{start.get('short_authentication_string')}, MACs {start.get('message_authentication_codes')}")
        peer_key = peer.call("ext_ei_sas_create", txn=flow.id)["key"]
        commitment = peer.call("ext_ei_sas_commitment", txn=flow.id, start=start)["commitment"]
        flow.send("m.key.verification.accept", {
            "method": "m.sas.v1", "key_agreement_protocol": "curve25519-hkdf-sha256", "hash": "sha256",
            "message_authentication_code": "hkdf-hmac-sha256.v2", "short_authentication_string": ["decimal", "emoji"],
            "commitment": commitment})
        app_key = flow.take("m.key.verification.key")["key"]
        flow.send("m.key.verification.key", {"key": peer_key})
        peer.call("ext_ei_sas_establish", txn=flow.id, key=app_key)
        codes = peer.call("ext_ei_sas_codes", txn=flow.id, starter=[me.user_id, mac, app_key],
                          accepter=[other.user_id, peer.device_id, peer_key])
    else:
        open_chat(t, app, person.name)
        content = {"msgtype": "m.key.verification.request", "body": f"{other.user_id} is asking to verify your key",
                   "from_device": peer.device_id, "methods": METHODS, "to": me.user_id}
        flow_id = peer.call("send_event", room=person.room, type="m.room.message", content=content)["event_id"]
        flow = PeerFlow(t, peer, me, mac, person.room, flow_id)
        t.wait(f"{person.name}: the incoming request's sheet", lambda: sheet_says(app, "wants to verify with you"), 90)
        t.note(f"{person.name}: {other.user_id}'s m.key.verification.request in the direct chat ({flow_id[:14]}…) "
               f"opened the “Verify” window: “The other device wants to verify with you.”")
        press_in_sheet(t, app, "Accept")
        ready = flow.take("m.key.verification.ready")
        t.check("m.sas.v1" in ready.get("methods", []) and ready.get("from_device") == mac,
                f"{person.name}: Accept sent m.key.verification.ready from the Mac {mac} with {ready.get('methods')}")
        start = dict(SAS_START, from_device=peer.device_id)
        start_sent = dict(start, **{"m.relates_to": {"rel_type": "m.reference", "event_id": flow.id}})
        flow.send("m.key.verification.start", start)
        accept = flow.take("m.key.verification.accept")
        # nio's own accept carries no `method`, so none is required here.
        t.check(accept.get("key_agreement_protocol") == "curve25519-hkdf-sha256" and accept.get("hash") == "sha256"
                and accept.get("message_authentication_code") == "hkdf-hmac-sha256.v2"
                and "emoji" in accept.get("short_authentication_string", []) and accept.get("commitment"),
                f"{person.name}: the Mac answered {person.name}'s start with m.key.verification.accept "
                f"{ {k: v for k, v in accept.items() if k not in ('commitment', 'm.relates_to')} }")
        peer_key = peer.call("ext_ei_sas_create", txn=flow.id)["key"]
        flow.send("m.key.verification.key", {"key": peer_key})
        app_key = flow.take("m.key.verification.key")["key"]
        committed = peer.call("ext_ei_sas_check_commitment", key=app_key, start=start_sent,
                              commitment=accept.get("commitment"))
        t.check(committed.get("accepted"), f"{person.name}: the Mac's SAS key matches the commitment of its accept "
                                           f"(sha256 over its key and the start as sent)")
        peer.call("ext_ei_sas_establish", txn=flow.id, key=app_key)
        codes = peer.call("ext_ei_sas_codes", txn=flow.id, starter=[other.user_id, peer.device_id, peer_key],
                          accepter=[me.user_id, mac, app_key])

    seen["flow"] = flow
    expected = [table[i] for i in codes["emoji"]]
    t.wait(f"{person.name}: the sheet's emoji", lambda: sheet_says(app, EMOJI_SENTENCE), 90)
    shown, names = t.wait(f"{person.name}: seven emoji and their names in the sheet", lambda: sheet_emoji(app, table), 60)
    t.check([plain(e) for e in shown] == [plain(e) for e, _ in expected],
            f"{person.name}: the sheet shows {' '.join(shown)}; vodozemac on {other.user_id}'s side computes indices "
            f"{codes['emoji']} = {' '.join(e for e, _ in expected)} (nio's table)")
    seen["emoji"] = shown
    seen["names"] = names
    seen["expected_names"] = [n for _, n in expected]

    peer_mac = peer.call("ext_ei_sas_mac", txn=flow.id, sender=[other.user_id, peer.device_id], receiver=[me.user_id, mac],
                         keys=[[f"ed25519:{peer.device_id}", person.identity["device_key"]],
                               [f"ed25519:{person.identity['master']}", person.identity["master"]]])["content"]
    peer_mac.pop("transaction_id", None)

    if outcome == "mismatch":
        flow.send("m.key.verification.mac", peer_mac)  # the other side said they match; this user says they don't
        press_in_sheet(t, app, "They Don't Match")
        cancel = flow.take("m.key.verification.cancel")
        t.check(cancel.get("code") == "m.mismatched_sas",
                f"{person.name}: They Don't Match sent m.key.verification.cancel {cancel.get('code')} "
                f"(“{cancel.get('reason')}”)")
        words = t.wait(f"{person.name}: the sheet to say nothing was verified",
                       lambda: sheet_says(app, "didn't match"), 60)
        t.check(any("nothing was verified" in w for w in words),
                f"{person.name}: the sheet says “{next(w for w in words if 'match' in w)}”")
        left = flow.kinds_seen()
        t.check("m.key.verification.mac" not in left and "m.key.verification.done" not in left,
                f"{person.name}: the Mac sent no MAC and no done after the mismatch (left over: {left or 'nothing'})")
        press_in_sheet(t, app, "Done")
        return seen

    if starter == "app":
        flow.send("m.key.verification.mac", peer_mac)
        press_in_sheet(t, app, "They Match")
    else:
        press_in_sheet(t, app, "They Match")
    app_mac = flow.take("m.key.verification.mac")
    app_mac_ids = sorted(app_mac.get("mac", {}))
    known = {f"ed25519:{mac}": alice_keys["device_key"]}
    if alice_keys.get("master_key"):
        known[f"ed25519:{alice_keys['master_key']}"] = alice_keys["master_key"]
    checked = peer.call("ext_ei_sas_check_mac", txn=flow.id, sender=[me.user_id, mac],
                        receiver=[other.user_id, peer.device_id], mac=app_mac, expected=known)
    t.check(checked.get("accepted") and f"ed25519:{mac}" in app_mac_ids,
            f"{person.name}: vodozemac on {other.user_id}'s side accepts the Mac's MAC over {app_mac_ids} "
            f"(the Mac's device key{' and alice’s master key' if len(app_mac_ids) > 1 else ''})"
            + ("" if checked.get("accepted") else f": {checked.get('error')}"))
    if starter == "peer":
        flow.send("m.key.verification.mac", peer_mac)
    done = flow.take("m.key.verification.done")
    flow.send("m.key.verification.done", {})
    t.note(f"{person.name}: the Mac sent m.key.verification.done {flow.transport}" + (f" ({done})" if done else ""))
    t.wait(f"{person.name}: the sheet to say Verified.", lambda: sheet_says(app, "Verified."), 90)
    t.note(f"{person.name}: the sheet says “Verified.”")
    press_in_sheet(t, app, "Done")
    return seen


def look_at_qr(t: Row, app: kit.App, report: List[str]) -> None:
    """What QR verification offers on the method choice, read through Accessibility only (no camera, no screenshot)."""
    nodes = sheet_nodes(app)
    images = [n for n in nodes if n["role"] == "AXImage"]
    code = next((n for n in images if QR_LABEL in (n.get("description", "") + n.get("title", ""))), None)
    if code is None:
        report.append(f"the method choice shows no QR code although the peer offered m.qr_code.scan.v1 and "
                      f"m.reciprocate.v1 (images: {[n.get('description') for n in images]})")
    else:
        exposed = {k: code.get(k) for k in ("value", "title", "identifier") if code.get(k)}
        report.append(f"the Mac shows its QR code (AXImage “{code.get('description')}”); its contents are "
                      + (f"exposed as {exposed}" if exposed.get("value") else
                         "NOT exposed through Accessibility (no value), so the peer cannot read the code without a "
                         "camera or a screenshot"))
    if sheet_button(nodes, "Scan Their Code"):
        press_in_sheet(t, app, "Scan Their Code")
        problem = t.wait("the sheet's answer to Scan Their Code", lambda: sheet_says(app, CAMERA_PROBLEM), 30)
        report.append("“Scan Their Code” is offered; in the suite bundle (no cameras, nothing asked) it says “"
                      + next(s for s in problem if CAMERA_PROBLEM in s) + "”")
    else:
        report.append("“Scan Their Code” is not offered")


def steps_events_of(viewer: matrix.User, room: str, sender: str) -> List[Dict[str, Any]]:
    """`sender`'s non-state events in `room` as the server holds them, newest 100."""
    chunk = viewer.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?dir=b&limit=100").get("chunk", [])
    return [e for e in chunk if e.get("sender") == sender and "state_key" not in e]


def keep_evidence(t: Row, app: kit.App, what: str) -> None:
    """Writes the window's tree and the app process's log lines of its verification, ui and intents categories into
    the row's folder (kept with --keep), for the defect file."""
    stem = re.sub(r"[^a-z0-9]+", "-", what.lower()).strip("-")
    (t.folder / f"tree-{stem}.jsonl").write_text("\n".join(json.dumps(n, ensure_ascii=False) for n in app.tree()))
    lines = [f"{e.get('timestamp', '')} [{e.get('category')}] {e.get('eventMessage', '')}"
             for e in t.log(f"processID == {app.pid} AND category IN {{\"verification\", \"ui\", \"intents\"}}")]
    (t.folder / f"log-{stem}.txt").write_text("\n".join(lines))
    t.note(f"kept the window's tree and {len(lines)} log lines in {t.folder}/*-{stem}.*")


def log_leaks(t: Row, pids: List[int], words: List[str]) -> List[str]:
    entries = t.log(" OR ".join(f"processID == {pid}" for pid in pids))
    return [f"[{e.get('category')}] {e.get('eventMessage', '')[:160]}" for e in entries
            if any(w in e.get("eventMessage", "") for w in words)]


# MARK: The row


@row("D3", "Verify a person by emoji (SAS) both ways, a mismatch leaves no trust; what QR offers without a camera",
     unlocked=True)
def d3(t: Row) -> None:
    table = nio_emoji_table()
    oracle = Oracle(t)
    server = t.server()
    alice = server.register("alice")
    host = NioHost(t)
    bob, carol, dave = (Person(t, host, server, name) for name in ("bob", "carol", "dave"))
    t.note("bob, carol and dave are matrix-nio devices, each with a cross-signing identity published by the EI "
           "driver (master, self-signing, user-signing; the device signed)")

    app = t.launch(agent=False)
    mac = steps.sign_in(t, app, server, alice)
    own = t.wait("alice's cross-signing identity (master, self-signing, user-signing) on the server",
                 lambda: (lambda c: c if c["master_key"] and c["user_signing_key"] else None)(
                     cross_signing(alice, alice.user_id)), 120)
    device_key = (own["answer"].get("device_keys") or {}).get(alice.user_id, {}).get(mac, {}).get(
        "keys", {}).get(f"ed25519:{mac}")
    alice_keys = {"device_key": device_key, "master_key": own["master_key"]}
    t.check(signed_by(oracle, own["user_signing"], alice.user_id, own["master_key"]) == "valid",
            f"the app set up alice's identity: master {own['master_key'][:8]}…, user-signing "
            f"{own['user_signing_key'][:8]}… signed by the master (vodozemac accepts the signature)")

    for person in (bob, carol, dave):
        person.name = f"{person.user.localpart} {secrets.token_hex(2)}"
        person.room = accept_direct_chat(t, app, alice, person.peer, person.name)
        person.peer.call("ext_ei_nio_track", user=alice.user_id)
        person.peer.sync()
    t.note("bob, carol and dave each created an encrypted direct chat with alice; the window accepted all three")

    def signature_on(person: Person) -> str:
        return signed_by(oracle, cross_signing(alice, person.user.user_id)["master"], alice.user_id,
                         own["user_signing_key"])

    for person in (bob, carol, dave):
        t.check(signature_on(person) == "absent",
                f"before: the server lists {person.user.user_id}'s master key without a signature by alice")

    problems: List[str] = []
    qr: List[str] = []
    shown: Dict[str, Tuple[bool, str]] = {}

    def attempt(what: str, body: Callable[[], None]) -> None:
        try:
            body()
        except Fail as failure:
            problems.append(f"{what}: {failure}")
            t.note(f"{what} FAILED: {failure}; sheet: {sheet_texts(sheet_nodes(app))}")
            keep_evidence(t, app, what)
            try:
                close_sheet(t, app)
            except Fail as stuck:
                problems.append(f"after {what}: {stuck}")

    languages = json.loads(kit.run(["/usr/bin/defaults", "read", "-g", "AppleLanguages"], check=False).stdout
                           .replace("(", "[").replace(")", "]") or "[]")
    first_english = bool(languages) and languages[0].split("-")[0] == "en"

    def names_checked(person: Person, seen: Dict[str, Any]) -> None:
        """Notes the language of the emoji's names. The row compares the emoji themselves; names in the second
        language although English is first are a known defect (d4.md, d6.md), noted here and not failed on."""
        shown, expected = seen.get("names", []), seen.get("expected_names", [])
        known = first_english and [n.lower() for n in shown] != [n.lower() for n in expected]
        t.note(f"{person.name}: the sheet names the emoji {shown} (languages {languages})"
               + (f"; not the English {expected}: known defect, filed in d4.md and d6.md" if known else ""))

    # 1. A mismatch, started by the other side, whose MAC arrives before the user says the emoji differ.
    def mismatch() -> None:
        names_checked(dave, run_sas(t, app, alice, mac, dave, "peer", "mismatch", table, alice_keys))
    attempt("mismatch with dave (dave starts)", mismatch)

    # 2. The app starts with bob; the QR choices are read on the way.
    def app_starts() -> None:
        names_checked(bob, run_sas(t, app, alice, mac, bob, "app", "match", table, alice_keys, qr_report=qr))
        t.wait("alice's signature on bob's master key on the server", lambda: signature_on(bob) != "absent", 90)
        t.check(signature_on(bob) == "valid", f"after: the server lists bob's master key signed by alice's "
                                              f"user-signing key {own['user_signing_key'][:8]}…, and vodozemac accepts "
                                              f"the signature")
    attempt("the app starts, with bob", app_starts)

    # 3. carol starts.
    def peer_starts() -> None:
        names_checked(carol, run_sas(t, app, alice, mac, carol, "peer", "match", table, alice_keys))
        t.wait("alice's signature on carol's master key on the server", lambda: signature_on(carol) != "absent", 90)
        t.check(signature_on(carol) == "valid", f"after: the server lists carol's master key signed by alice's "
                                                f"user-signing key, and vodozemac accepts the signature")
    attempt("carol starts", peer_starts)

    for note in qr:
        t.note("QR: " + note)

    # No trust after the mismatch, read after both later flows ended (so the absence is read late, not early).
    after = signature_on(dave)
    if after != "absent":
        problems.append(f"after the mismatch the server lists dave's master key with a signature by alice ({after})")
    else:
        t.note("after the mismatch and two later verifications, dave's master key still carries no signature by alice")

    # What the window says about each person afterwards.
    for person, verified in ((bob, True), (carol, True), (dave, False)):
        try:
            says, label = person_shown_verified(t, app, person.name, person.user.user_id)
        except Fail as failure:
            problems.append(f"{person.user.user_id}'s profile could not be read: {failure}")
            keep_evidence(t, app, f"profile {person.user.localpart}")
            continue
        t.note(f"{person.user.user_id}'s profile in the details of “{person.name}” reads “{label}”")
        (t.folder / f"tree-details-{person.user.localpart}.jsonl").write_text(
            "\n".join(json.dumps(n, ensure_ascii=False) for n in app.tree()))
        if says != verified:
            problems.append(f"the window shows {person.user.user_id} as {'verified' if says else 'not verified'} "
                            f"(profile “{label}”) although the server "
                            f"{'holds' if verified else 'holds no'} alice's signature on their master key")

    leaks = log_leaks(t, [app.pid], [alice.password])
    if leaks:
        problems.append(f"alice's password is in the app's unified log: {leaks[:3]}")
    if problems:
        raise Fail(" | ".join(problems))
