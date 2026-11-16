"""D7. History restored from the key backup after signing in on a new device, both ways round.

1. The account is built outside the app, as the owner's account already is: alice's old phone (a matrix-nio device,
   vodozemac underneath) and bob (matrix-nio) hold encrypted conversations in two rooms, over several Megolm sessions.
   The phone publishes a cross-signing identity (Tests/Peers/EI/ext_ei_verify.py) and the EI identity driver
   (Tests/Peers/EI/identity_driver.py, written from the spec) stores the identity and a new key backup's private key in
   secret storage under a new recovery key, and uploads the phone's real Megolm sessions, encrypted to the backup's key
   with vodozemac's PkEncryption. Fabric then signs in on an empty data folder: the old messages must say they cannot
   be read, why, and how to fix it; after the recovery key is entered in Settings they must read in the room opened
   before and in one opened after, and scrolling back must keep decrypting older sessions. Neither nio device syncs
   after Fabric signs in, so no key can reach the Mac except from the backup.
2. The other way round: Fabric sets up recovery and turns key backup on for an account it uses; the backup on the server
   is opened outside the app with the recovery key Fabric showed (recovery key -> secret storage -> backup key ->
   vodozemac PkDecryption) and its sessions must decrypt the room's events as the server holds them. Fabric's data folder
   is then removed and Fabric signs in again; after the recovery key the messages read.
Throughout, the recovery key, the secret-storage key, the backup key, the passwords and the message texts must not
appear anywhere in the unified log (all processes, from the row's start).
"""

from __future__ import annotations

import json
import os
import re
import secrets
import shutil
import subprocess
import threading
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row

PEERS = kit.REPO / "Tests" / "Peers"
EI = PEERS / "EI"
PYTHON = kit.TOOLS / "venv" / "bin" / "python3"

UNREADABLE = steps.UNREADABLE_WORDS
RECOVERY_KEY = re.compile(r"^[1-9A-HJ-NP-Za-km-z]{4}( [1-9A-HJ-NP-Za-km-z]{4}){11}$")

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


# The backup oracle: secret storage, key backup and Megolm, judged with the EI drivers (identity_driver, ssss_driver,
# checker) and vodozemac, sharing no code with Fabric. Run as `python -c ORACLE <EI folder>`.
ORACLE = r'''
import json, sys, urllib.parse
sys.path.insert(0, sys.argv[1])
import vodozemac as v
import checker, identity_driver, ssss_driver
b64, unb64 = ssss_driver.b64, ssss_driver.unb64
BACKUP = "m.megolm_backup.v1"

def driver(a):
    d = identity_driver.Driver()
    d.cmd_configure({"base_url": a["base"], "user_id": a["user_id"], "access_token": a["token"],
                     "password": a.get("password")})
    return d

def raw(value):
    return value if isinstance(value, bytes) else value.to_bytes()

def build(a):
    """Secret storage under a new recovery key holding the given cross-signing seeds and a new backup's key; the backup
    signed by the master key; the given Megolm sessions uploaded into it, encrypted to its public key."""
    d = driver(a)
    storage = d.cmd_new_secret_storage_key({})
    d.cmd_describe_key(storage)
    for name, seed in a["seeds"].items():
        d.cmd_store_secret({"name": name, "key_id": storage["key_id"], "key": storage["key"], "secret": seed})
    d.cmd_set_default(storage)
    backup = d.cmd_create_backup({"master_seed": a["seeds"]["m.cross_signing.master"]})
    d.cmd_store_secret({"name": BACKUP, "key_id": storage["key_id"], "key": storage["key"], "secret": backup["private_key"]})
    recipient = v.Curve25519PublicKey.from_base64(backup["public_key"])
    rooms = {}
    for s in a["sessions"]:
        plaintext = json.dumps({"algorithm": "m.megolm.v1.aes-sha2", "sender_key": s["sender_key"],
                                "session_key": s["exported"], "sender_claimed_keys": {"ed25519": s["ed25519"]},
                                "forwarding_curve25519_key_chain": []}).encode()
        message = v.PkEncryption.from_key(recipient).encrypt(plaintext)
        rooms.setdefault(s["room_id"], {"sessions": {}})["sessions"][s["session_id"]] = {
            "first_message_index": s["first_known_index"], "forwarded_count": 0, "is_verified": True,
            "session_data": {"ephemeral": b64(raw(message.ephemeral_key)), "ciphertext": b64(message.ciphertext),
                             "mac": b64(message.mac)}}
    version = urllib.parse.quote(backup["version"], safe="")
    _, answer = d.request("PUT", f"/_matrix/client/v3/room_keys/keys?version={version}", {"rooms": rooms})
    return {"recovery_key": storage["recovery_key"], "ssss_key": storage["key"], "key_id": storage["key_id"],
            "version": backup["version"], "backup_private": backup["private_key"], "backup_public": backup["public_key"],
            "count": answer.get("count")}

def open_backup(a):
    """Opens the account's key backup with a recovery key the way any client must: the recovery key decoded, checked
    against the default secret-storage key's description, the backup key decrypted from secret storage, its public key
    compared with the server's backup version, then every backed-up session decrypted with PkDecryption."""
    d = driver(a)
    decoded = ssss_driver.Driver().cmd_recovery_decode({"text": a["recovery_key"]})
    if not decoded.get("accepted"):
        return {"problem": f"the recovery key does not decode: {decoded.get('error')}"}
    key = decoded["key"]
    default = (d.cmd_get_account_data({"type": "m.secret_storage.default_key"})["content"] or {}).get("key")
    if not default:
        return {"problem": "the account has no default secret-storage key"}
    description = d.cmd_get_account_data({"type": f"m.secret_storage.key.{default}"})["content"] or {}
    check = ssss_driver.Driver().cmd_verify_key_check({"key": key, "iv": description.get("iv", ""),
                                                        "mac": description.get("mac", "")})
    if not check.get("accepted"):
        return {"problem": f"the recovery key is not the default secret-storage key {default} (its check MAC differs)"}
    opened = {}
    for name in ("m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing", BACKUP):
        entry = ((d.cmd_get_account_data({"type": name})["content"] or {}).get("encrypted") or {}).get(default)
        secret = checker.decrypt_entry(name, unb64(key), entry) if entry else None
        opened[name] = checker.derived_public(name, secret)
        if name == BACKUP:
            backup_secret = secret
    if backup_secret is None:
        return {"problem": "secret storage holds no m.megolm_backup.v1 that the recovery key opens", "opened": opened}
    version = d.cmd_get_backup_version({})["version"]
    if not version:
        return {"problem": "the server holds no key backup", "opened": opened}
    published = version.get("auth_data", {}).get("public_key")
    decryption = v.PkDecryption.from_key(v.Curve25519SecretKey.from_bytes(backup_secret))
    _, keys = d.request("GET", f"/_matrix/client/v3/room_keys/keys?version={urllib.parse.quote(version['version'], safe='')}")
    sessions, failures = [], []
    for room_id, room in (keys.get("rooms") or {}).items():
        for session_id, data in (room.get("sessions") or {}).items():
            sd = data.get("session_data", {})
            try:
                plain = json.loads(decryption.decrypt(v.Message.from_base64(sd["ciphertext"], sd["mac"], sd["ephemeral"])))
                sessions.append({"room_id": room_id, "session_id": session_id, "session_key": plain["session_key"],
                                 "sender_key": plain.get("sender_key"), "algorithm": plain.get("algorithm"),
                                 "first_message_index": data.get("first_message_index")})
            except Exception as error:
                failures.append(f"{room_id}/{session_id}: {type(error).__name__}: {error}")
    return {"version": version["version"], "algorithm": version.get("algorithm"),
            "public_matches": published == opened[BACKUP], "opened": opened, "sessions": sessions, "failures": failures}

def decrypt(a):
    """Decrypts each server event {event_id, session_id, ciphertext} with the backed-up session of its id."""
    by_id = {s["session_id"]: s for s in a["sessions"]}
    out = {}
    for event in a["events"]:
        s = by_id.get(event["session_id"])
        if s is None:
            out[event["event_id"]] = {"error": "no backed-up session"}
            continue
        try:
            inbound = v.InboundGroupSession.import_session(v.ExportedSessionKey(s["session_key"]))
            plain = inbound.decrypt(v.MegolmMessage.from_base64(event["ciphertext"]))
            content = json.loads(plain.plaintext).get("content", {})
            out[event["event_id"]] = {"body": content.get("body")}
        except Exception as error:
            out[event["event_id"]] = {"error": f"{type(error).__name__}: {error}"}
    return {"events": out}

COMMANDS = {"build": build, "open_backup": open_backup, "decrypt": decrypt}
for line in sys.stdin:
    message = json.loads(line)
    try:
        result = COMMANDS[message["cmd"]](message.get("args") or {})
        sys.stdout.write(json.dumps({"id": message["id"], "ok": True, "result": result}) + "\n")
    except Exception as error:
        sys.stdout.write(json.dumps({"id": message["id"], "ok": False, "error": f"{type(error).__name__}: {error}"}) + "\n")
    sys.stdout.flush()
'''

# A nio extension (written into the row's folder and loaded by Tests/Peers/nio/peer_host.py): every inbound Megolm
# session nio holds, exported at its first known index with nio's own code.
NIO_SESSIONS = '''
async def ext_d7_sessions(peer, args):
    found = []
    for s in peer.client.olm.inbound_group_store:
        found.append({"room_id": s.room_id, "session_id": s.id, "sender_key": s.sender_key, "ed25519": s.ed25519,
                      "first_known_index": s.first_known_index, "exported": s.export_session(s.first_known_index)})
    return {"sessions": found}


def register(peer):
    peer.commands["ext_d7_sessions"] = ext_d7_sessions
'''


class Oracle(Lines):
    def __init__(self, t: Row):
        super().__init__(t, ["-c", ORACLE, str(EI)], "backup-oracle")

    def call(self, command: str, timeout: float = 120, **args: Any) -> Dict[str, Any]:
        return self.request({"cmd": command, "args": args}, timeout)


class NioHost(Lines):
    """One nio peer host for the row (Tests/Peers/nio/peer_host.py) with the EI and sync extensions and this row's own."""

    def __init__(self, t: Row):
        super().__init__(t, [str(PEERS / "nio" / "peer_host.py")], "nio-host")
        self.extensions = [str(EI), str(PEERS / "sync"), str(self._own(t))]
        self.count = 0

    @staticmethod
    def _own(t: Row) -> Path:
        folder = t.folder / "nio-d7"
        folder.mkdir(exist_ok=True)
        (folder / "ext_d7_sessions.py").write_text(NIO_SESSIONS)
        return folder

    def open(self, user: matrix.User, device_name: str) -> "NioPeer":
        self.count += 1
        peer = NioPeer(self, f"p{self.count}", user)
        self.request({"peer": peer.name, "cmd": "open_peer", "args": {"extensions": self.extensions}}, 60)
        peer.device_id = peer.call("login", homeserver=user.base, user_id=user.user_id, password=user.password,
                                   device_name=device_name)["device_id"]
        peer.sync()
        peer.call("ext_ei_verify_drain")
        return peer


class NioPeer:
    """One nio device; its sync is driven by the row, never by nio's own loop (the EI extension syncs by itself)."""

    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host, self.name, self.user = host, name, user
        self.device_id = ""

    def call(self, command: str, timeout: float = 120, **args: Any) -> Dict[str, Any]:
        return self.host.request({"peer": self.name, "cmd": command, "args": args}, timeout)

    def sync(self) -> None:
        self.call("sync_once", timeout_ms=0)

    def decrypted(self, room: str) -> Dict[str, str]:
        """event id -> body of the room messages this peer's syncs delivered and nio decrypted."""
        with self.host.lock:
            return {e["data"]["event_id"]: e["data"].get("body") for e in self.host.events
                    if e.get("peer") == self.name and e.get("event") == "room_message"
                    and e["data"].get("room_id") == room and e["data"].get("decrypted")}


# MARK: The server's view


def encrypted_events(user: matrix.User, room: str) -> List[Dict[str, Any]]:
    """Every m.room.encrypted event of `room` as the server holds it, oldest first: {event_id, sender, session_id,
    ciphertext, algorithm}."""
    found: List[Dict[str, Any]] = []
    token = None
    for _ in range(20):
        path = f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?dir=b&limit=100"
        answer = user.call("GET", path + (f"&from={matrix.quote(token)}" if token else ""))
        chunk = answer.get("chunk", [])
        for event in chunk:
            if event.get("type") == "m.room.encrypted":
                content = event.get("content", {})
                found.append({"event_id": event["event_id"], "sender": event.get("sender"),
                              "session_id": content.get("session_id"), "ciphertext": content.get("ciphertext"),
                              "algorithm": content.get("algorithm")})
        token = answer.get("end")
        if not chunk or not token:
            break
    return list(reversed(found))


def signed_by_self_signing_key(viewer: matrix.User, user_id: str, device: str) -> bool:
    answer = viewer.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {user_id: []}})
    ssk = (answer.get("self_signing_keys") or {}).get(user_id, {})
    ssk_ids = list(ssk.get("keys", {}).keys())
    signatures = answer.get("device_keys", {}).get(user_id, {}).get(device, {}).get("signatures", {}).get(user_id, {})
    return bool(ssk_ids) and ssk_ids[0] in signatures


def backup_version(user: matrix.User) -> Optional[Dict[str, Any]]:
    try:
        return user.call("GET", "/_matrix/client/v3/room_keys/version")
    except matrix.MatrixError as error:
        if error.status == 404:
            return None
        raise


# MARK: The window


def window_paths(app: kit.App) -> List[Dict[str, Any]]:
    return [n for n in app.tree(1) if n["role"] == "AXWindow"]


def inside(nodes: List[Dict[str, Any]], window: str) -> List[Dict[str, Any]]:
    return [n for n in nodes if window and n["path"].startswith(window + "/")]


def words(node: Dict[str, Any]) -> str:
    return " ".join(node.get(k, "") for k in ("title", "description", "value") if node.get(k))


def main_window(app: Optional[kit.App], nodes: Optional[List[Dict[str, Any]]] = None) -> str:
    """The path of the window that holds the sidebar's Home."""
    nodes = nodes if nodes is not None else (app.tree() if app else [])
    for node in nodes:
        if node["role"] == "AXRadioButton" and "Home" in words(node):
            return node["path"].split("/")[0]
    return ""


def messages_table(nodes: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """The main window's timeline: the table labelled “Messages”."""
    window = main_window(None, nodes)
    return next((n for n in inside(nodes, window) if n["role"] == "AXTable" and n.get("description") == "Messages"), None)


def timeline_rows(app: kit.App) -> List[Dict[str, Any]]:
    """The timeline's rows in the main window, top to bottom: each row's cell, which carries the row's words (sender,
    time, text) in its description."""
    nodes = app.tree()
    table = messages_table(nodes)
    if table is None:
        return []
    return [n for n in inside(nodes, table["path"]) if n["role"] == "AXCell" and words(n)]


def unreadable(rows: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    return [r for r in rows if any(s in words(r) for s in UNREADABLE)]


def shown_bodies(rows: List[Dict[str, Any]], bodies: List[str]) -> List[str]:
    text = "\n".join(words(r) for r in rows)
    return [b for b in bodies if b in text]


def open_room(t: Row, app: kit.App, name: str) -> None:
    steps.wait_shows(t, app, name, timeout=90)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 30, role="AXTextArea", label="Message")


def settings_window(app: kit.App, nodes: Optional[List[Dict[str, Any]]] = None) -> str:
    """The path of the Settings window: the window that holds the list “Settings sections”."""
    nodes = nodes if nodes is not None else app.tree()
    hit = next((n for n in nodes if n["role"] == "AXList" and n.get("description") == "Settings sections"), None)
    return hit["path"].split("/")[0] if hit else ""


def settings_nodes(app: kit.App) -> List[Dict[str, Any]]:
    """Everything outside the main window: the Settings window and any sheet it presents."""
    nodes = app.tree()
    main = main_window(None, nodes)
    return [n for n in nodes if main and not (n["path"] == main or n["path"].startswith(main + "/"))]


def settings_texts(app: kit.App) -> List[str]:
    return [words(n) for n in settings_nodes(app) if words(n)]


def press_in_settings(t: Row, app: kit.App, title: str, timeout: float = 60) -> None:
    """Presses the first enabled control titled `title` in Settings or its sheet, by path."""
    def find() -> Optional[Dict[str, Any]]:
        return next((n for n in settings_nodes(app) if title in (n.get("title"), n.get("description"))
                     and (n["role"] in ("AXButton", "AXLink", "AXCheckBox") or "AXPress" in n.get("actions", []))
                     and n.get("enabled", True)), None)
    act(t, app, "press", find, f"the enabled “{title}” control in Settings", timeout)


def act(t: Row, app: kit.App, verb: str, find: Callable[[], Optional[Dict[str, Any]]], what: str,
        timeout: float = 60) -> None:
    """Finds the element again and acts on it by path until the driver accepts: a path can move, and the driver
    sometimes finds no window for an instant, between a read of the tree and the action."""
    errors: List[str] = []

    def done() -> bool:
        node = find()
        if node is None:
            return False
        result = app.ax(verb, f"path={node['path']}", check=False)
        if result.returncode != 0:
            errors.append(result.stderr.strip()[:80])
        return result.returncode == 0
    try:
        t.wait(what, done, timeout, interval=1)
    except Fail:
        raise Fail(f"{what}: the driver did not {verb} it within {timeout:g} s ({errors[-3:]})") from None
    if errors:
        t.note(f"{what}: the driver missed {len(errors)} time(s) first ({errors[-1]})")


# The rows of “Settings sections”: the account, Add Account…, the separator, then the eight panes in their fixed
# order (SettingsPaneKind), Privacy & Security fifth.
PRIVACY_ROW = 7


def row_name(nodes: List[Dict[str, Any]], row: Dict[str, Any]) -> str:
    """What a Settings sections row says: the first named element inside its cell (where the app puts the name, and
    what VoiceOver reads for a list row, as row K6S reads it), else the row's own name."""
    named = next((n for n in nodes if n["path"].startswith(row["path"] + "/") and words(n)), None)
    return words(named) if named else words(row)


def open_privacy(t: Row, app: kit.App, problems: Optional["Problems"] = None) -> None:
    name = kit.plist_value(app.row.bundle, "CFBundleName")
    if not settings_window(app):
        app.menu(f"{name}/Settings…")
    window = t.wait("the Settings window", lambda: settings_window(app), 30)
    nodes = app.tree()
    listing = next(n for n in inside(nodes, window) if n["role"] == "AXList" and n.get("description") == "Settings sections")
    rows = [n for n in nodes if n["role"] == "AXRow" and n["path"].rsplit("/", 1)[0] == listing["path"]]
    labelled = next((r for r in rows if "Privacy" in row_name(nodes, r)), None)
    if problems is not None:
        problems.check(labelled is not None or not rows,
                       f"the Settings sections list names its rows through Accessibility (its {len(rows)} rows read "
                       f"{[row_name(nodes, r) for r in rows][:4]}…)")
    target = labelled or (rows[PRIVACY_ROW] if len(rows) > PRIVACY_ROW else None)
    if target is None:
        raise Fail(f"the Settings sections list has {len(rows)} rows; no Privacy & security row to choose")
    act(t, app, "select", lambda: target, "the Privacy & security row", 30)
    t.wait("the Privacy & security pane's This Mac group", lambda: "This Mac" in settings_texts(app), 30)


def close_settings(t: Row, app: kit.App) -> None:
    """Closes the Settings window, so it covers nothing of the main window."""
    window = settings_window(app)
    if not window:
        return
    inner = inside(app.tree(), window)
    button = next((n for n in inner if n["subrole"] == "AXCloseButton"), None) or \
        next((n for n in inner if n["role"] == "AXButton" and n.get("description") == "Close"
              and n["path"].count("/") <= 2), None)
    if button is None:
        raise Fail("the Settings window has no close button through Accessibility")
    act(t, app, "press", lambda: button, "the Settings window's close button", 30)
    t.wait("the Settings window to close", lambda: not settings_window(app), 20)


def enter_recovery_key(t: Row, app: kit.App, key: str, problems: Optional["Problems"] = None) -> str:
    """Settings > Privacy & security > Enter Recovery Key…, the key typed into the sheet's field, Continue; returns the
    result sentence the status strip shows."""
    open_privacy(t, app, problems)
    press_in_settings(t, app, "Enter Recovery Key…")
    t.wait("the sheet's “Recovery key” field",
           lambda: next((n for n in settings_nodes(app) if n["subrole"] == "AXSecureTextField"), None), 30)

    def typed() -> bool:
        # Never through `app.set`: its failure message would carry the key into the row's evidence.
        return app.ax("set", "subrole=AXSecureTextField", key, check=False).returncode == 0
    if not t.wait("the recovery key to be typed into the sheet's secure field", lambda: typed() or None, 30, interval=1):
        raise Fail("the sheet's secure field refused the recovery key")
    press_in_settings(t, app, "Continue", 30)
    outcomes = ("Your recovery key was accepted.", "Your backup key was accepted.", "That ", "Something went wrong",
                "This is taking longer", "Fabric has not loaded", "None of your devices", "This device does not")
    return t.wait("the status strip's result after Continue",
                  lambda: next((s for s in settings_texts(app) if s.startswith(outcomes)), None), 180)


GAP = "Load missing messages"


def scroll_back(t: Row, app: kit.App, bodies: List[str], timeout: float = 300) -> Dict[str, Any]:
    """Scrolls the timeline back a page at a time (its scroll area's AXScrollUpByPage) until the oldest of `bodies`
    shows or the top stops moving for a while. When the top stays on the gap row “Load missing messages” (scrolling
    did not load what lies behind it), the row presses it and counts that. Returns every body seen, every unreadable
    row met on the way, the pages scrolled, the gap presses and the top rows at the end."""
    seen: Dict[str, bool] = {}
    unreadable_met: List[str] = []
    deadline = time.monotonic() + timeout
    last_top, still, pages, presses, top_rows, pressed = "", 0, 0, 0, [], ""
    while time.monotonic() < deadline:
        nodes = app.tree()
        table = messages_table(nodes)
        if table is None:
            break
        inner = inside(nodes, table["path"])
        rows = [n for n in inner if n["role"] == "AXCell" and words(n)]
        for body in shown_bodies(rows, bodies):
            seen[body] = True
        unreadable_met += [words(r)[:80] for r in unreadable(rows) if words(r)[:80] not in unreadable_met]
        top_rows = [words(r)[:60] for r in rows[:3]]
        if bodies[0] in seen or not rows:
            break
        top = words(rows[0])
        still = still + 1 if top == last_top else 0
        if still > 30:
            break
        last_top = top
        if GAP in top and still >= 4:
            # The gap row offers its button as a custom action (“Name:Load missing messages …”), not AXPress.
            gap = next((n for n in inner if GAP in words(n)
                        and any(GAP in a for a in n.get("actions", [])) or n["role"] == "AXButton" and GAP in words(n)),
                       rows[0])
            custom = next((a for a in gap.get("actions", []) if GAP in a), None)
            result = app.ax("action", f"path={gap['path']}", custom, check=False) if custom else \
                app.ax("press", f"path={gap['path']}", check=False)
            pressed = f"{gap['role']} {words(gap)[:40]!r} actions {gap.get('actions')} -> exit {result.returncode}"
            presses += 1
            still = 0
        else:
            area = table["path"].rsplit("/", 1)[0]
            app.ax("action", f"path={area}", "AXScrollUpByPage", check=False)
            pages += 1
        time.sleep(0.5)
    return {"seen": [b for b in bodies if b in seen], "unreadable": unreadable_met, "pages": pages, "presses": presses,
            "top": top_rows, "pressed": pressed}


def quit_app(t: Row, app: kit.App) -> None:
    """Quits through the app's menu; a menu bar the driver did not find yet is asked for again (at most 5 times)."""
    for attempt in range(5):
        try:
            app.quit(60)
            return
        except Fail as failure:
            if "no menu bar" not in str(failure) or attempt == 4:
                raise
            t.wait("the app's menu bar", lambda: app.ax("tree", "0", check=False).returncode == 0, 10, interval=2)


def leaks(t: Row, secrets_: List[str]) -> List[str]:
    """Unified log entries since the row began, of every app process the row launched (picked by process id, never by
    path), that contain any of `secrets_`. The secrets are matched here, never put in a `log` predicate: macOS logs
    each `log` command line, so a predicate would write them into the very log it searches."""
    values = [s for s in secrets_ if s]
    pids = sorted({app.pid for app in t.apps})
    if not pids:
        return []
    entries = t.log(" OR ".join(f"processID == {pid}" for pid in pids))
    t.note(f"log scan: {len(entries)} unified-log entries of the app processes {pids} since the row began")
    found: List[str] = []
    for entry in entries:
        message = entry.get("eventMessage", "")
        hit = next((s for s in values if s in message), None)
        if hit:
            found.append(f"pid {entry.get('processID')} {entry.get('subsystem', '')}/{entry.get('category', '')}: "
                         f"a secret of {len(hit)} chars")
    return found


def key_forms(key: str) -> List[str]:
    """The recovery key as typed and as one compact string, and its first and last three groups."""
    groups = key.split()
    return [key, "".join(groups), " ".join(groups[:3]), "".join(groups[:3]), " ".join(groups[-3:]), "".join(groups[-3:])]


class Problems:
    """Checks that do not stop the row: each failed one is noted at once and the row fails at the end with all."""

    def __init__(self, t: Row):
        self.t = t
        self.failed: List[str] = []

    def check(self, condition: bool, evidence: str) -> bool:
        if condition:
            self.t.note(evidence)
        else:
            self.t.note("NOT MET: " + evidence)
            self.failed.append(evidence)
        return condition

    def finish(self) -> None:
        if self.failed:
            raise Fail(f"{len(self.failed)} check(s) not met: " + " | ".join(f[:200] for f in self.failed))


# MARK: The row


@row("D7", "History restored from backup after sign-in on a new device", unlocked=True)
def d7(t: Row) -> None:
    server = t.server()
    alice, bob, dana = server.register("alice"), server.register("bob"), server.register("dana")
    oracle = Oracle(t)
    host = NioHost(t)
    problems = Problems(t)
    secret_words: List[str] = [alice.password, dana.password]

    # 1. The account, built outside the app: alice's phone and bob talk in two encrypted rooms over several sessions.
    phone = host.open(alice, "alice's old phone")
    bobs = host.open(bob, "bob's nio")
    identity = phone.call("ext_ei_verify_identity", password=alice.password)
    tag = secrets.token_hex(2)
    before_name, after_name = f"Opened before {tag}", f"Opened after {tag}"
    rooms: Dict[str, str] = {}
    for name in (before_name, after_name):
        rooms[name] = bobs.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
        phone.call("join", room=rooms[name])
    bobs.sync()
    old: Dict[str, List[str]] = {before_name: [], after_name: []}
    word = secrets.token_hex(3)
    for index in range(1, 61):  # room "before": four Megolm sessions of bob's and one of the phone's
        if index > 1 and index % 15 == 1:
            bobs.call("ext_ei_rotate", room=rooms[before_name])
        sender = phone if index in (8, 9) else bobs
        body = f"history {index:02d} {word}"
        sender.call("send_text", room=rooms[before_name], body=body)
        old[before_name].append(body)
    for index in range(1, 6):
        body = f"other room {index} {word}"
        bobs.call("send_text", room=rooms[after_name], body=body)
        old[after_name].append(body)
    secret_words += old[before_name] + old[after_name]

    used = {e["session_id"] for room in rooms.values() for e in encrypted_events(alice, room)}

    def phone_holds_all() -> List[Dict[str, Any]]:
        phone.sync()
        held = [s for s in phone.call("ext_d7_sessions")["sessions"] if s["room_id"] in rooms.values()]
        return held if used <= {s["session_id"] for s in held} else []
    sessions = t.wait("alice's phone (nio) to hold the Megolm session of every encrypted event in both rooms",
                      phone_holds_all, 180, interval=1)
    built = oracle.call("build", base=server.url, user_id=alice.user_id, token=alice.token, password=alice.password,
                        seeds=identity["seeds"], sessions=sessions)
    recovery_key = built["recovery_key"]
    secret_words += key_forms(recovery_key) + [built["ssss_key"], built["backup_private"]]
    per_room = {name: len([s for s in sessions if s["room_id"] == room]) for name, room in rooms.items()}
    version = backup_version(alice) or {}
    t.check(version.get("version") == built["version"] and version.get("count") == len(sessions)
            and per_room[before_name] >= 5,
            f"outside the app: alice's phone published a cross-signing identity and signed itself; secret storage holds "
            f"it and the backup key under a new recovery key; the server's backup {version.get('version')} holds "
            f"{version.get('count')} Megolm sessions exported by nio ({per_room[before_name]} for “{before_name}”, 60 "
            f"messages; {per_room[after_name]} for “{after_name}”, 5 messages); none was ever sent to the Mac")
    opened = oracle.call("open_backup", base=server.url, user_id=alice.user_id, token=alice.token,
                         recovery_key=recovery_key)
    check = oracle.call("decrypt", sessions=opened.get("sessions", []),
                        events=encrypted_events(alice, rooms[before_name]))["events"]
    t.check(opened.get("public_matches") and sorted(v.get("body") or "" for v in check.values()) == sorted(old[before_name]),
            f"the oracle opens that backup with the recovery key and its sessions decrypt all {len(check)} encrypted "
            f"events of “{before_name}” as the server holds them")

    # 2. Fabric signs in on an empty data folder. Neither nio device syncs again, so only the backup can give keys.
    app = t.launch(agent=False)
    mac = steps.sign_in(t, app, server, alice, keep_first_run=True)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, mac), 90)
    t.wait("the first-run pages after signing in", lambda: steps.first_run_page(app), 60)
    prompted = [s for s in app.texts() if s in ("Verify this Mac", "Use Another Device", "Use Recovery Key")]
    problems.check("Verify this Mac" in prompted and "Use Recovery Key" in prompted,
                   "right after signing in to an account that has a key backup, the window offers to verify this Mac "
                   f"or to enter the recovery key (found: {prompted or 'nothing'})")
    steps.skip_first_run(t, app)
    app.wait_for("the main window after signing in", 60, role="AXRadioButton", label="Home")
    open_room(t, app, before_name)
    locked = t.wait(f"the old messages of “{before_name}” to show as unreadable",
                    lambda: unreadable(timeline_rows(app)), 90)
    rows = timeline_rows(app)
    t.check(not shown_bodies(rows, old[before_name]),
            f"before the recovery key: “{before_name}” shows {len(unreadable(rows))} unreadable rows and no old text; "
            f"a row reads “{words(locked[0])[:120]}”")
    labels = sorted({words(r) for r in unreadable(rows)})
    explains = [label for label in labels if re.search(r"backup|recovery key|another device|verif|before this Mac|"
                                                       r"sent before|this device", label, re.I)]
    problems.check(bool(explains) and len(explains) == len(labels),
                   "each unreadable row says why it cannot be read and how to fix it (the key is in the key backup; "
                   f"enter the recovery key or verify this Mac): the rows say {[l[:100] for l in labels[:3]]}")

    sentence = enter_recovery_key(t, app, recovery_key, problems)
    problems.check(sentence.startswith(("Your recovery key was accepted.", "Your backup key was accepted.")),
                   f"Settings answers the recovery key with “{sentence}”")
    t.wait("Settings to say “This Mac is verified.”", lambda: "This Mac is verified." in settings_texts(app), 120)
    problems.check(t.wait("the server to show the Mac signed by alice's self-signing key",
                          lambda: signed_by_self_signing_key(bob, alice.user_id, mac), 60),
                   f"bob's /keys/query shows the Mac {mac} signed by alice's self-signing key")
    close_settings(t, app)

    newest = old[before_name][-15:]
    started = time.monotonic()
    try:
        t.wait(f"the newest old messages of “{before_name}” to read", lambda: len(shown_bodies(
            timeline_rows(app), newest)) >= 8 and not unreadable(timeline_rows(app)), 240, interval=1)
        problems.check(True, f"room opened before: {time.monotonic() - started:.0f} s after the key the rows read "
                             f"(“{shown_bodies(timeline_rows(app), newest)[-1]}” …) and none says it cannot be read")
    except Fail as failure:
        rows = timeline_rows(app)
        problems.check(False, f"room opened before: after the key, {len(unreadable(rows))} rows still unreadable and "
                              f"{len(shown_bodies(rows, newest))} of the newest 15 texts shown ({failure})")

    open_room(t, app, after_name)
    try:
        t.wait(f"every old message of “{after_name}” to read",
               lambda: len(shown_bodies(timeline_rows(app), old[after_name])) == 5, 180, interval=1)
        problems.check(not unreadable(timeline_rows(app)),
                       f"room opened after: all 5 old messages of “{after_name}” read, none says it cannot be read")
    except Fail as failure:
        problems.check(False, f"room opened after: {failure}")

    open_room(t, app, before_name)
    walked = scroll_back(t, app, old[before_name])
    missing = [b for b in old[before_name] if b not in walked["seen"]]
    problems.check(walked["presses"] == 0,
                   f"scrolling back through “{before_name}” loads older history by itself; it needed "
                   f"{walked['presses']} presses of “{GAP}” (last: {walked['pressed'] or 'none'})")
    problems.check(not missing and not walked["unreadable"],
                   f"scrolling back through “{before_name}”: {len(walked['seen'])} of 60 old messages read across its "
                   f"{per_room[before_name]} sessions, unreadable rows met: {len(walked['unreadable'])}"
                   + (f"; never read: {[m.split()[1] for m in missing][:20]}" if missing else "")
                   + (f"; e.g. “{walked['unreadable'][0]}”" if walked["unreadable"] else "")
                   + f"; {walked['pages']} pages up, {walked['presses']} presses of “{GAP}”, the top rows "
                     f"then read {walked['top']}")
    quit_app(t, app)

    # 3. The other way round: Fabric makes the backup, loses its data folder, and signs in again.
    t.new_root()  # alice's folder stays: `Row.new_root` numbers folders by counting them
    second = t.launch(agent=False)
    dana_mac = steps.sign_in(t, second, server, dana)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(dana, dana_mac), 90)
    fabric_name = f"Fabric's backup {tag}"
    fabric_room = bobs.call("create_room", name=fabric_name, invite=[dana.user_id], encrypted=True)["room_id"]
    open_room_by_accept(t, second, fabric_name)
    t.wait("dana's membership to be join", lambda: bob.membership(fabric_room, dana.user_id) == "join", 60)
    bobs.sync()
    fabric_texts = [f"to dana {i} {word}" for i in range(1, 4)]
    for body in fabric_texts:
        bobs.call("send_text", room=fabric_room, body=body)
    own = f"from dana's Mac {word}"
    second.set("role=AXTextArea;label=Message", own)
    second.press("role=AXButton;exact=Send")
    fabric_texts.append(own)
    secret_words += fabric_texts
    t.wait("the window to show bob's three messages and dana's own",
           lambda: len(shown_bodies(timeline_rows(second), fabric_texts)) == 4, 120)

    open_privacy(t, second)
    press_in_settings(t, second, "Set Up Recovery…")
    press_in_settings(t, second, "Continue", 30)
    made = t.wait("the recovery key Fabric shows once",
                  lambda: next((s for s in settings_texts(second) if RECOVERY_KEY.match(s.strip())), None), 180)
    fabric_key = made.strip()
    secret_words += key_forms(fabric_key)
    t.note("Settings > Set Up Recovery… showed a recovery key of 12 groups of 4 (not quoted here)")
    # Fabric keeps the key until the person confirms they saved it: its last group, then I Saved It (DESIGN 3.14).
    field = t.wait("the last-group field under the key",
                   lambda: next((n for n in settings_nodes(second) if n["role"] == "AXTextField"
                                 and "Last group of the key" in (n.get("title"), n.get("description"), n.get("label"))), None), 30)
    second.set(f"path={field['path']}", fabric_key.split()[-1])
    press_in_settings(t, second, "I Saved It", 30)
    t.wait("Settings to say “Your recovery key is saved.”", lambda: "Your recovery key is saved." in settings_texts(second), 30)
    press_in_settings(t, second, "Done", 30)
    if "Message keys are backed up to your server." not in settings_texts(second):
        press_in_settings(t, second, "Back up message keys", 30)
    t.wait("Settings to say “Message keys are backed up to your server.”",
           lambda: "Message keys are backed up to your server." in settings_texts(second), 120)

    events = encrypted_events(dana, fabric_room)

    def backup_reads_all() -> Optional[Dict[str, Any]]:
        opened = oracle.call("open_backup", base=server.url, user_id=dana.user_id, token=dana.token,
                             recovery_key=fabric_key)
        if opened.get("problem"):
            return None
        read = oracle.call("decrypt", sessions=opened["sessions"], events=events)["events"]
        bodies = [r.get("body") for r in read.values()]
        return {"opened": opened, "bodies": bodies} if all(b in bodies for b in fabric_texts) else None
    result = t.wait("the server's backup, opened outside the app with Fabric's recovery key, to decrypt the room",
                    backup_reads_all, 240, interval=3)
    opened = result["opened"]
    t.check(opened["public_matches"] and not opened["failures"],
            f"Fabric's backup {opened['version']} ({opened['algorithm']}): the recovery key Fabric showed opens secret "
            f"storage (cross-signing keys open: {sum(1 for k, v in opened['opened'].items() if v and 'cross' in k)}/3), "
            f"the backup key there matches the server's backup public key, and its {len(opened['sessions'])} sessions "
            f"decrypt all {len(events)} encrypted events of “{fabric_name}” to the texts sent, dana's own included")
    close_settings(t, second)
    quit_app(t, second)

    root_before = t.root
    t.new_root()
    shutil.rmtree(root_before, ignore_errors=True)
    t.check(not root_before.exists(), f"Fabric's data folder {root_before.name} is removed")
    third = t.launch(agent=False)
    again = steps.sign_in(t, third, server, dana)
    open_room(t, third, fabric_name)
    t.wait("dana's old messages to show as unreadable on the new sign-in", lambda: unreadable(timeline_rows(third)), 90)
    t.check(not shown_bodies(timeline_rows(third), fabric_texts),
            f"signed in again as a new device {again}: “{fabric_name}” shows its messages as unreadable")
    sentence = enter_recovery_key(t, third, fabric_key)
    problems.check(sentence.startswith(("Your recovery key was accepted.", "Your backup key was accepted.")),
                   f"Settings answers Fabric's own recovery key with “{sentence}”")
    close_settings(t, third)
    try:
        t.wait("the messages to read after Fabric's own recovery key",
               lambda: len(shown_bodies(timeline_rows(third), fabric_texts)) == 4
               and not unreadable(timeline_rows(third)), 240, interval=1)
        problems.check(True, f"after the key: all 4 messages of “{fabric_name}” read, dana's own included")
    except Fail as failure:
        problems.check(False, f"Fabric's own backup after removing its data folder: {failure}")

    # 4. No secret and no message text in the unified log, of any process, since the row began.
    leaked = leaks(t, secret_words)
    problems.check(not leaked, f"the app's unified log since the row began holds none of the {len(secret_words)} secrets "
                               f"(both recovery keys whole, compact and in parts, the secret-storage and backup keys, "
                               f"passwords, every message text)" + (f": LEAKED {leaked[:5]}" if leaked else ""))
    problems.finish()


def open_room_by_accept(t: Row, app: kit.App, name: str) -> None:
    """Opens an invitation to `name` from the sidebar and accepts it in the window."""
    steps.wait_shows(t, app, name, timeout=90)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the Accept button of “{name}”", 30, role="AXButton", exact="Accept")
    app.press("role=AXButton;exact=Accept")
    app.wait_for(f"the composer of “{name}”", 60, role="AXTextArea", label="Message")
