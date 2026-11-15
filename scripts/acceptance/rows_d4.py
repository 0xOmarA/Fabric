"""D4. Cross-signing against the real bundle: set up on first use, verify an own second device, reset the identity.

Every outcome is judged outside the app. The server's `POST /keys/query` gives the published keys; the vodozemac oracle
(Tests/Peers/EI/vodo_oracle.py, `ed25519_verify`) checks each signature over the canonical JSON itself, so a key the
app publishes with a bad or missing signature fails the row whatever the app says. The own second device is a
matrix-nio device of the same user whose EI driver (Tests/Peers/EI/ext_ei_verify.py) speaks the spec's SAS over
vodozemac: it computes the emoji the sheet must show and checks the app's MAC. Another user (bob, over the API)
shares a room with the user and is the "other users" of the reset: his /sync must list the user in
`device_lists.changed` and his `/keys/query` must return the new master key.
"""

from __future__ import annotations

import base64
import json
import os
import subprocess
import threading
import time
import uuid
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row

PEERS = kit.REPO / "Tests" / "Peers"
EI = PEERS / "EI"
PYTHON = kit.TOOLS / "venv" / "bin" / "python3"

# MARK: Independent processes (JSON lines over stdin/stdout, stopped with the row)


class Lines:
    """A JSON-lines child process in the tools' Python environment: answers by id, events kept in arrival order. It
    adds itself to the row's watches, so `Row.clean` stops it. Every request is bounded."""

    def __init__(self, t: Row, argv: List[str], name: str):
        if not PYTHON.exists():
            raise kit.SetupError(f"the tools' Python environment is missing ({PYTHON}); link .tools first")
        self.name = name
        self.log_path = t.folder / f"{name}.stderr.log"
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", TMPDIR=str(t.folder) + "/")
        self.process = subprocess.Popen([str(PYTHON), *argv], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=open(self.log_path, "w"), text=True, env=env, cwd=str(t.folder),
                                        start_new_session=True)
        self.answers: Dict[int, Dict[str, Any]] = {}
        self.events: List[Dict[str, Any]] = []
        self.lock = threading.Condition()
        self.next_id = 0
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
                    raise Fail(f"{self.name} {message.get('cmd')} did not answer within {timeout:g} s: {tail}")
                self.lock.wait(min(left, 0.5))
            answer = self.answers.pop(identifier)
        if not answer.get("ok"):
            raise Fail(f"{self.name} {message.get('cmd')} failed: {answer.get('error')}")
        return answer.get("result") or {}

    def stop(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
                self.process.wait(5)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()


class Oracle(Lines):
    """vodozemac's primitives (Tests/Peers/EI/vodo_oracle.py)."""

    def __init__(self, t: Row):
        super().__init__(t, [str(EI / "vodo_oracle.py")], "vodo-oracle")

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.request({"cmd": command, "args": args}, timeout)


class NioHost(Lines):
    """One matrix-nio peer host (Tests/Peers/nio/peer_host.py) with the EI extensions on every peer."""

    def __init__(self, t: Row):
        super().__init__(t, [str(PEERS / "nio" / "peer_host.py")], "nio-host")
        self.count = 0

    def open(self, user: matrix.User, device_name: str) -> "NioPeer":
        """A nio device of `user`, signed in with the password (a device of its own), its keys uploaded."""
        self.count += 1
        peer = NioPeer(self, f"p{self.count}", user)
        self.request({"peer": peer.name, "cmd": "open_peer", "args": {"extensions": [str(EI)]}}, 60)
        peer.device_id = peer.call("login", homeserver=user.base, user_id=user.user_id, password=user.password,
                                   device_name=device_name)["device_id"]
        peer.call("sync_once", timeout_ms=0)
        peer.drain()  # the EI driver captures to-device events from its first call on
        return peer


class NioPeer:
    """One nio device. Its sync is driven by the row (the EI commands sync by themselves), never by nio's own loop."""

    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host, self.name, self.user, self.user_id = host, name, user, user.user_id
        self.device_id = ""

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.host.request({"peer": self.name, "cmd": command, "args": args}, timeout)

    def drain(self) -> List[Dict[str, Any]]:
        """Syncs once and returns every to-device event the EI driver captured and no one took yet."""
        return self.call("ext_ei_verify_drain", timeout_s=0)["events"]


# The spec's SAS emoji table (client-server API, "SAS method: emoji"), index -> (emoji, name): written from the spec,
# not from Fabric. The emoji are compared without variation selectors.
SAS_EMOJI = [("🐶", "Dog"), ("🐱", "Cat"), ("🦁", "Lion"), ("🐎", "Horse"), ("🦄", "Unicorn"), ("🐷", "Pig"),
             ("🐘", "Elephant"), ("🐰", "Rabbit"), ("🐼", "Panda"), ("🐓", "Rooster"), ("🐧", "Penguin"),
             ("🐢", "Turtle"), ("🐟", "Fish"), ("🐙", "Octopus"), ("🦋", "Butterfly"), ("🌷", "Flower"),
             ("🌳", "Tree"), ("🌵", "Cactus"), ("🍄", "Mushroom"), ("🌏", "Globe"), ("🌙", "Moon"), ("☁️", "Cloud"),
             ("🔥", "Fire"), ("🍌", "Banana"), ("🍎", "Apple"), ("🍓", "Strawberry"), ("🌽", "Corn"), ("🍕", "Pizza"),
             ("🎂", "Cake"), ("❤️", "Heart"), ("😀", "Smiley"), ("🤖", "Robot"), ("🎩", "Hat"), ("👓", "Glasses"),
             ("🔧", "Spanner"), ("🎅", "Santa"), ("👍", "Thumbs Up"), ("☂️", "Umbrella"), ("⌛", "Hourglass"),
             ("⏰", "Clock"), ("🎁", "Gift"), ("💡", "Light Bulb"), ("📕", "Book"), ("✏️", "Pencil"),
             ("📎", "Paperclip"), ("✂️", "Scissors"), ("🔒", "Lock"), ("🔑", "Key"), ("🔨", "Hammer"),
             ("☎️", "Telephone"), ("🏁", "Flag"), ("🚂", "Train"), ("🚲", "Bicycle"), ("✈️", "Aeroplane"),
             ("🚀", "Rocket"), ("🏆", "Trophy"), ("⚽", "Ball"), ("🎸", "Guitar"), ("🎺", "Trumpet"), ("🔔", "Bell"),
             ("⚓", "Anchor"), ("🎧", "Headphones"), ("📁", "Folder"), ("📌", "Pin")]


def bare(emoji: str) -> str:
    return emoji.replace("️", "").strip()


class SpecSas:
    """One request-less SAS (`m.sas.v1`, hkdf-hmac-sha256.v2) the nio peer starts with one device of a user, every
    step the spec's to-device event, every value computed by vodozemac in the peer's EI driver."""

    def __init__(self, t: Row, peer: NioPeer, user_id: str, device_id: str):
        self.t, self.peer, self.user_id, self.device_id = t, peer, user_id, device_id
        self.txn = uuid.uuid4().hex
        self.unread: List[Dict[str, Any]] = []
        self.start = {"transaction_id": self.txn, "from_device": peer.device_id, "method": "m.sas.v1",
                      "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"],
                      "message_authentication_codes": ["hkdf-hmac-sha256.v2"],
                      "short_authentication_string": ["decimal", "emoji"]}
        self.own_key = ""
        self.commitment = ""

    def send(self, event_type: str, content: Dict[str, Any]) -> None:
        self.peer.call("ext_ei_verify_send", type=event_type, user=self.user_id, device=self.device_id, content=content)

    def begin(self) -> None:
        self.send("m.key.verification.start", self.start)

    def _collect(self) -> None:
        self.unread += [e for e in self.peer.drain() if e.get("sender") == self.user_id
                        and e.get("content", {}).get("transaction_id") == self.txn]

    def take(self, event_type: str, timeout: float = 60) -> Dict[str, Any]:
        def found() -> Optional[Dict[str, Any]]:
            if not any(e["type"] == event_type for e in self.unread):
                self._collect()
            cancel = next((e for e in self.unread if e["type"] == "m.key.verification.cancel"), None)
            if cancel:
                raise Fail(f"the app cancelled the verification: {cancel['content']}")
            return next((e for e in self.unread if e["type"] == event_type), None)
        event = self.t.wait(f"the app's {event_type} at the phone", found, timeout, interval=0.5)
        self.unread.remove(event)
        return event["content"]

    def send_key(self) -> None:
        self.commitment = self.take("m.key.verification.accept")["commitment"]
        self.own_key = self.peer.call("ext_ei_sas_create", txn=self.txn)["key"]
        self.send("m.key.verification.key", {"transaction_id": self.txn, "key": self.own_key})

    def codes(self) -> Dict[str, List[int]]:
        their_key = self.take("m.key.verification.key")["key"]
        checked = self.peer.call("ext_ei_sas_check_commitment", key=their_key, start=self.start,
                                 commitment=self.commitment)
        self.t.check(checked["accepted"], "the app's SAS key matches the commitment of its accept (vodozemac)")
        self.peer.call("ext_ei_sas_establish", txn=self.txn, key=their_key)
        return self.peer.call("ext_ei_sas_codes", txn=self.txn,
                              starter=[self.peer.user_id, self.peer.device_id, self.own_key],
                              accepter=[self.user_id, self.device_id, their_key])

    def send_mac(self, keys: List[List[str]]) -> None:
        mac = self.peer.call("ext_ei_sas_mac", txn=self.txn, sender=[self.peer.user_id, self.peer.device_id],
                             receiver=[self.user_id, self.device_id], keys=keys)
        self.send("m.key.verification.mac", mac["content"])

    def their_mac_accepted(self, expected: Dict[str, str]) -> Dict[str, Any]:
        mac = self.take("m.key.verification.mac")
        if sorted(mac.get("mac", {})) != sorted(expected):
            return {"accepted": False, "error": f"the MAC names {sorted(mac.get('mac', {}))}, not {sorted(expected)}"}
        return self.peer.call("ext_ei_sas_check_mac", txn=self.txn, sender=[self.user_id, self.device_id],
                              receiver=[self.peer.user_id, self.peer.device_id], mac=mac, expected=expected)


# MARK: What the server publishes, judged with vodozemac


def canonical(obj: Dict[str, Any]) -> bytes:
    """The spec's canonical JSON of a signed object (without `signatures` and `unsigned`)."""
    return json.dumps({k: v for k, v in obj.items() if k not in ("signatures", "unsigned")}, ensure_ascii=False,
                      separators=(",", ":"), sort_keys=True).encode("utf-8")


def valid_signature(oracle: Oracle, obj: Optional[Dict[str, Any]], user_id: str, public: Optional[str]) -> bool:
    """Whether `obj` carries a signature by `user_id`'s Ed25519 key `public` that vodozemac accepts."""
    if not obj or not public:
        return False
    signature = obj.get("signatures", {}).get(user_id, {}).get(f"ed25519:{public}")
    if not signature:
        return False
    message = base64.b64encode(canonical(obj)).decode().rstrip("=")
    return bool(oracle.call("ed25519_verify", key=public, signature=signature, message=message).get("accepted"))


def keys_query(viewer: matrix.User, user_id: str) -> Dict[str, Any]:
    return viewer.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {user_id: []}})


# Seconds after Cancel on the reset's question during which the published identity must not change.
CANCEL_QUIET_S = 10


def identity(oracle: Oracle, viewer: matrix.User, user_id: str, devices: List[str]) -> Dict[str, Any]:
    """`user_id`'s published cross-signing identity as `viewer` reads it, judged with vodozemac: the three public keys,
    whether each is a well-formed key object of its usage, whether the master key signs the self-signing and the
    user-signing key, and for each of `devices` whether the self-signing key signs it."""
    answer = keys_query(viewer, user_id)
    found: Dict[str, Any] = {"devices": {}}
    for usage, field in (("master", "master_keys"), ("self_signing", "self_signing_keys"),
                         ("user_signing", "user_signing_keys")):
        obj = (answer.get(field) or {}).get(user_id)
        keys = (obj or {}).get("keys", {})
        public = next(iter(keys.values()), None)
        found[usage] = public
        found[usage + "_object"] = obj
        found[usage + "_well_formed"] = bool(obj) and obj.get("user_id") == user_id and usage in obj.get("usage", []) \
            and len(keys) == 1 and next(iter(keys)) == f"ed25519:{public}"
    master = found["master"]
    found["self_signing_signed"] = valid_signature(oracle, found["self_signing_object"], user_id, master)
    found["user_signing_signed"] = valid_signature(oracle, found["user_signing_object"], user_id, master)
    listed = (answer.get("device_keys") or {}).get(user_id, {})
    for device_id in devices:
        device = listed.get(device_id)
        found["devices"][device_id] = {
            "listed": bool(device),
            "key": ((device or {}).get("keys") or {}).get(f"ed25519:{device_id}"),
            "signed": valid_signature(oracle, device, user_id, found["self_signing"]),
            "signers": sorted(((device or {}).get("signatures") or {}).get(user_id, {}).keys()),
        }
    # The spec gives the user-signing key to its owner only, so another user's view is complete without it.
    own = viewer.user_id == user_id
    usages = ("master", "self_signing", "user_signing") if own else ("master", "self_signing")
    found["complete"] = all(found[u] and found[u + "_well_formed"] for u in usages) and found["self_signing_signed"] \
        and (found["user_signing_signed"] or not own)
    return found


def short(key: Optional[str]) -> str:
    return (key or "none")[:10] + "…"


def sync_token(user: matrix.User) -> str:
    return user.call("GET", "/_matrix/client/v3/sync?timeout=0")["next_batch"]


def changed_since(user: matrix.User, since: str) -> List[str]:
    answer = user.call("GET", f"/_matrix/client/v3/sync?timeout=0&since={matrix.quote(since)}")
    return (answer.get("device_lists") or {}).get("changed", [])


# MARK: Windows


# A window is chosen by what it holds, from one snapshot of the tree: its path (`w0`, `w1`, ...) follows the windows'
# order, which changes as windows come and go, so a path from one read never names the window of the next.
Pick = Callable[[Dict[str, Any], List[Dict[str, Any]]], bool]


def window(app: kit.App, pick: Pick) -> Tuple[str, List[Dict[str, Any]]]:
    """The path and the elements of the first window `pick` accepts, read in one tree; ("", []) when none does. Sheets
    count after the windows: the verification flow is a sheet on the main window (develop 9d9d0b389)."""
    tree = app.tree()
    tops = [n for n in tree if n["role"] == "AXWindow" and "/" not in n["path"]] + [n for n in tree if n["role"] == "AXSheet"]
    for top in tops:
        kids = [n for n in tree if n["path"].startswith(top["path"] + "/")]
        if pick(top, kids):
            return top["path"], kids
    return "", []


def on_fresh_paths(t: Row, what: str, find: Callable[[], Any], act: Callable[[Any], None], timeout: float = 30) -> Any:
    """Finds elements with `find` (one tree read) and acts on their paths with `act`; when a window moved between the
    read and the act (the path no longer matches), reads again and acts again, until `timeout`."""
    deadline = time.monotonic() + timeout
    while True:
        found = t.wait(what, find, max(1.0, deadline - time.monotonic()))
        try:
            act(found)
            return found
        except Fail as failure:
            if "no element matches" not in str(failure) or time.monotonic() > deadline:
                raise
            t.note(f"a window moved while acting on {what}; read the tree again")


def titled(title: str) -> Pick:
    return lambda top, kids: top.get("title") == title


def holding(role: str = "", subrole: str = "", text: str = "") -> Pick:
    """A window holding an element of `role`/`subrole` whose label contains `text`."""
    return lambda top, kids: any((not role or n["role"] == role) and (not subrole or n.get("subrole") == subrole)
                                 and text in label(n) for n in kids)


def texts_in(app: kit.App, pick: Pick) -> List[str]:
    found = []
    for node in window(app, pick)[1]:
        for key in ("value", "title", "description"):
            if node.get(key):
                found.append(node[key])
                break
    return found


def button_in(app: kit.App, pick: Pick, title: str) -> Optional[Dict[str, Any]]:
    return next((n for n in window(app, pick)[1] if n["role"] in ("AXButton", "AXLink")
                 and title in (n.get("title"), n.get("description"))), None)


def press_in(t: Row, app: kit.App, pick: Pick, title: str, timeout: float = 30) -> None:
    """Presses the button (or link) `title` of the window `pick` chooses, by its path in the same read, so a
    same-named button of another window is never pressed."""
    try:
        on_fresh_paths(t, f"the “{title}” button", lambda: button_in(app, pick, title),
                       lambda node: app.press(f"path={node['path']}"), timeout)
    except Fail as failure:
        if "no element matches" in str(failure):
            raise
        path, kids = window(app, pick)
        shown = [(n["role"], label(n)[:60], n.get("actions")) for n in kids if label(n)]
        raise Fail(f"{failure}; the window ({path or 'none'}) shows {shown[-30:]}") from None


VERIFY = titled("Verify")
SETTINGS = holding(role="AXList", text="Settings sections")


def submit_password(t: Row, app: kit.App, password: str) -> None:
    """Types `password` into the password sheet and presses the Continue of that sheet (the innermost sheet or window
    holding the field), read in one tree, never another Continue of the same window."""
    def found() -> Optional[Tuple[Dict[str, Any], Dict[str, Any]]]:
        tree = app.tree()
        field = next((n for n in tree if n.get("subrole") == "AXSecureTextField"), None)
        if not field:
            return None
        holders = [n["path"] for n in tree if n["role"] in ("AXSheet", "AXWindow")
                   and field["path"].startswith(n["path"] + "/")]
        scope = max(holders, key=len, default=field["path"].split("/")[0])
        button = next((n for n in tree if n["path"].startswith(scope + "/") and n["role"] == "AXButton"
                       and "Continue" in (n.get("title"), n.get("description"))), None)
        return (field, button) if button else None
    on_fresh_paths(t, "the password sheet's field", found, lambda pair: app.set(f"path={pair[0]['path']}", password))
    on_fresh_paths(t, "the password sheet's Continue", found, lambda pair: app.press(f"path={pair[1]['path']}"))


# The Settings list's fixed panes after the account rows, Add Account… and the hairline (SettingsPaneKind's order).
SETTINGS_PANES = ["Notifications", "Appearance", "Messages & media", "Calls", "Privacy & security", "Agents", "Storage",
                  "Advanced"]


def label(node: Dict[str, Any]) -> str:
    return node.get("title", "") + node.get("description", "") + node.get("value", "")


def open_privacy(t: Row, app: kit.App) -> Pick:
    """Opens Settings… and its Privacy & security pane; returns the pick of the Settings window. The pane's row is
    chosen by its label; while the list's rows carry none (defect 1 of .build/acceptance-defects/accounts-rooms.md), by its
    place, and the pane's own This Mac line then proves the right pane opened."""
    name = kit.plist_value(app.row.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    t.wait("the Settings window and its sections list", lambda: window(app, SETTINGS)[0], 30)

    def privacy_row() -> Optional[Tuple[Dict[str, Any], bool, int]]:
        kids = window(app, SETTINGS)[1]
        rows = [n for n in kids if n["role"] == "AXRow"]
        labelled = next((n for n in kids if n["role"] in ("AXRow", "AXCell") and "Privacy & security" in label(n)), None)
        if labelled:
            return labelled, True, len(rows)
        index = len(rows) - len(SETTINGS_PANES) + SETTINGS_PANES.index("Privacy & security")
        return (rows[index], False, len(rows)) if 0 <= index < len(rows) else None
    node, by_label, count = on_fresh_paths(t, "the Privacy & security row", privacy_row,
                                           lambda found: app.select(f"path={found[0]['path']}"))
    if by_label:
        t.note("chose “Privacy & security” in the Settings list by its label")
    else:
        t.note(f"the Settings list's {count} rows carry no label through Accessibility (defect 1 of "
               f"accounts-rooms.md); chose row {count - len(SETTINGS_PANES) + 5}, the place of “Privacy & security”")
    t.wait("the Privacy & security pane's This Mac line",
           lambda: any(s.startswith("This Mac") for s in texts_in(app, SETTINGS)), 30)
    return SETTINGS


# MARK: The row


@row("D4", "Cross-signing: set up on first use, verify an own second device, reset the identity", unlocked=True)
def d4(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    oracle = Oracle(t)
    shared = bob.create_room("D4 shared room", invite=[alice.user_id])
    alice.join(shared)

    # 1. Set up on first use: signing in is all the user does.
    scan = kit.LeakScan(t)
    app = t.launch(agent=False)
    mac = steps.sign_in(t, app, server, alice)
    first = t.wait("alice's cross-signing identity on the server, complete, signing the Mac",
                   lambda: (lambda s: s if s["complete"] and s["devices"][mac]["signed"] else None)(
                       identity(oracle, alice, alice.user_id, [mac])), 120, interval=1)
    t.check(first["complete"], f"set up on first use: the server publishes master {short(first['master'])}, "
                               f"self-signing {short(first['self_signing'])} and user-signing "
                               f"{short(first['user_signing'])}, each a well-formed key of its usage; vodozemac accepts "
                               f"the master key's signatures on the self-signing and user-signing keys")
    t.check(first["devices"][mac]["signed"], f"vodozemac accepts the self-signing key's signature on the Mac {mac}")
    seen_by_bob = identity(oracle, bob, alice.user_id, [mac])
    t.check(seen_by_bob["master"] == first["master"] and seen_by_bob["devices"][mac]["signed"],
            "bob's /keys/query returns the same master key and the Mac signed by the self-signing key")
    open_privacy(t, app)
    t.wait("Settings to say “This Mac is verified.”", lambda: "This Mac is verified." in texts_in(app, SETTINGS), 60)
    t.note("Settings > Privacy & security says “This Mac is verified.”")

    # 2. An own second device: alice's nio phone starts a SAS with the Mac; she answers it in the app.
    host = NioHost(t)
    phone = host.open(alice, "alice's phone")
    phone_key = phone.call("ext_ei_verify_device_key")["key"]
    before = identity(oracle, alice, alice.user_id, [phone.device_id])
    t.check(before["devices"][phone.device_id]["listed"] and not before["devices"][phone.device_id]["signed"],
            f"before: the server lists alice's phone {phone.device_id} and no self-signing signature on it")
    sas = SpecSas(t, phone, alice.user_id, mac)
    sas.begin()

    press_in(t, app, VERIFY, "Accept", 60)
    sas.send_key()
    codes = sas.codes()
    expected = [SAS_EMOJI[i] for i in codes["emoji"]]
    t.wait("the sheet's symbols", lambda: any("Check that these symbols are the same" in s
                                              for s in texts_in(app, VERIFY)), 60)
    shown = [s for s in texts_in(app, VERIFY) if bare(s) in {bare(e) for e, _ in SAS_EMOJI}]
    t.check([bare(s) for s in shown] == [bare(e) for e, _ in expected],
            f"the sheet shows {' '.join(shown)}; vodozemac on the phone computes {' '.join(e for e, _ in expected)} "
            f"({', '.join(n for _, n in expected)})")
    names = [s for s in texts_in(app, VERIFY) if s.lower() in {n.lower() for _, n in SAS_EMOJI}]
    t.note(f"the sheet names them {', '.join(names)}" if names else
           f"the sheet does not name the symbols with the spec's English names, though the app runs in English "
           f"(defect D4-1 of .build/acceptance-defects/d4.md); its texts are {texts_in(app, VERIFY)}")
    sas.send_mac([[f"ed25519:{phone.device_id}", phone_key]])
    press_in(t, app, VERIFY, "They Match")
    mac_answer = sas.their_mac_accepted({f"ed25519:{mac}": first["devices"][mac]["key"],
                                         f"ed25519:{first['master']}": first["master"]})
    t.check(mac_answer.get("accepted"), "vodozemac on the phone accepts the app's MAC over the Mac's device key and "
                                        f"alice's master key ({mac_answer.get('error', 'ok')})")
    signed = t.wait("the phone signed by alice's self-signing key on the server",
                    lambda: (lambda s: s if s["devices"][phone.device_id]["signed"] else None)(
                        identity(oracle, alice, alice.user_id, [phone.device_id])), 60, interval=1)
    t.check(signed["self_signing"] == first["self_signing"],
            f"after: the server lists the phone {phone.device_id} signed by the self-signing key "
            f"{short(first['self_signing'])}; vodozemac accepts the signature over the phone's device keys")
    t.wait("the sheet to say “Verified.”", lambda: "Verified." in texts_in(app, VERIFY), 30)
    press_in(t, app, VERIFY, "Done")

    # 3. Reset the identity from Settings; bob shares a room with alice and watches.
    since = sync_token(bob)
    # First the question alone changes nothing: while it shows, and after Cancel, the server publishes the same
    # identity.
    press_in(t, app, SETTINGS, "Reset Identity…")
    t.wait("the reset's confirmation", lambda: "Reset your identity?" in texts_in(app, SETTINGS), 30)
    asking = identity(oracle, alice, alice.user_id, [])["master"]
    press_in(t, app, SETTINGS, "Cancel")
    t.wait("the confirmation to close after Cancel, Settings still showing Reset Identity…",
           lambda: (lambda shown: "Reset your identity?" not in shown and "Reset Identity…" in shown)(
               texts_in(app, SETTINGS)), 30)
    quiet = time.monotonic()
    while time.monotonic() - quiet < CANCEL_QUIET_S:
        if identity(oracle, alice, alice.user_id, [])["master"] != first["master"]:
            break
        time.sleep(1)
    kept = identity(oracle, alice, alice.user_id, [])["master"]
    t.check(asking == first["master"] and kept == first["master"],
            f"Reset Identity… waits for its confirmation: while “Reset your identity?” showed, and {CANCEL_QUIET_S} s "
            f"after Cancel, the server still publishes master {short(first['master'])} (read {short(asking)}, then "
            f"{short(kept)})")
    press_in(t, app, SETTINGS, "Reset Identity…")
    t.wait("the reset's confirmation", lambda: "Reset your identity?" in texts_in(app, SETTINGS), 30)
    t.note("the confirmation says: " + " ".join(s for s in texts_in(app, SETTINGS) if s.endswith(".")
                                                 and ("verified" in s or "identity" in s or "recovery" in s)))
    press_in(t, app, SETTINGS, "Continue")
    try:
        secure = t.wait("a password prompt, or the new identity on the server",
                        lambda: app.find(subrole="AXSecureTextField") or (
                            identity(oracle, alice, alice.user_id, [])["master"] not in (None, first["master"])), 90)
    except Fail as failure:
        raise Fail(f"after Reset Identity… > Continue: {failure}; Settings shows "
                   f"{texts_in(app, SETTINGS)[-8:]}") from None
    if isinstance(secure, dict):
        submit_password(t, app, alice.password)
        t.note("the reset asked for the account password in a sheet; it was typed through Accessibility")
    after = t.wait("a new identity on the server that signs the Mac",
                   lambda: (lambda s: s if s["master"] not in (None, first["master"]) and s["complete"]
                            and s["devices"][mac]["signed"] else None)(
                       identity(oracle, alice, alice.user_id, [mac, phone.device_id])), 120, interval=1)
    old = {first["master"], first["self_signing"], first["user_signing"]}
    new = {after["master"], after["self_signing"], after["user_signing"]}
    t.check(not old & new, f"after the reset the server publishes master {short(after['master'])}, self-signing "
                           f"{short(after['self_signing'])} and user-signing {short(after['user_signing'])}: none of "
                           f"the three old keys is published any more")
    t.check(after["complete"] and after["devices"][mac]["signed"],
            "vodozemac accepts the new master key's signatures on the new self-signing and user-signing keys and the "
            "new self-signing key's signature on the Mac")
    t.check(not after["devices"][phone.device_id]["signed"],
            f"the phone is not signed by the new self-signing key (it has to be verified again); its signers are "
            f"{after['devices'][phone.device_id]['signers']}")
    changed = t.wait("bob's /sync to list alice in device_lists.changed",
                     lambda: alice.user_id in changed_since(bob, since), 60, interval=1)
    seen = identity(oracle, bob, alice.user_id, [mac])
    t.check(bool(changed) and seen["master"] == after["master"] and seen["master"] != first["master"],
            f"bob, who shares a room with alice, is told her keys changed (device_lists.changed) and his /keys/query "
            f"now returns master {short(seen['master'])}, not {short(first['master'])}")
    t.wait("Settings to say “This Mac is verified.” after the reset",
           lambda: "This Mac is verified." in texts_in(app, SETTINGS), 60)
    t.note("Settings says “This Mac is verified.” after the reset")
    leaks = scan.leaks([alice.password])
    t.check(not leaks, f"the app's unified log never holds alice's password ({len(leaks)} entries: {leaks[:2]})")
