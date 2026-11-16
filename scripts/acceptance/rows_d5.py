"""D5: secret storage and the recovery key, key backup create and restore, export and import of keys.

What checks it from outside the app:

- the sender is a matrix-nio peer (vodozemac underneath) that writes in an encrypted room;
- secret storage is judged by Tests/Peers/EI/checker.py and ssss_driver.py: the spec's secret-storage cipher and
  recovery-key codec written from the spec text in Python (pycryptodome, pyca/cryptography), sharing no code with
  Fabric. It reads the account data and published keys from the server with the user's own token, decodes the recovery
  key the window showed, and opens every secret with it;
- the key backup is read from the server (`/room_keys/version`, `/room_keys/keys`) and decrypted with vodozemac's
  PkDecryption (Tests/Peers/EI/vodo_oracle.py) under the backup key taken out of secret storage with the recovery key;
  each backed-up Megolm session is imported into vodozemac and must decrypt the sender's event as the server holds it;
- restore is judged by the window of a second Mac on a fresh data folder, whose old messages are unreadable until the
  recovery key is entered and then show their text, while the first Mac is not running and so cannot share keys;
- the unified log of the row's app processes (by process id) is scanned for the recovery key, the secret-storage key,
  the backup key, every backed-up session key, the export passphrase typed, the password and the message texts.

Weak points: the secret-storage cipher and recovery-key codec are this repository's reading of the spec (level L3); a
misreading Fabric shares would pass. The backup and Megolm checks are vodozemac's own code. The log scan leaves out
Apple's connection-level subsystems (network, CFNetwork, xpc, runningboard) to keep the stream small, and sees only
what the stream delivered (the app's private values are redacted there, as on any Mac). Export and import cannot be
driven at all: the suite bundle has no way to choose a file other than the system save and open panels.
"""

from __future__ import annotations

import base64
import json
import os
import queue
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
NIO_EXTENSIONS = [PEERS / "EI", PEERS / "sync"]
NIO_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"
BASE58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
RECOVERY_KEY = re.compile(rf"^[{BASE58}]{{4}}( [{BASE58}]{{1,4}}){{8,}}$")
UNREADABLE = steps.UNREADABLE_WORDS


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii").rstrip("=")


def unb64(text: str) -> bytes:
    return base64.b64decode(text + "=" * (-len(text) % 4))


# MARK: The spec drivers of Tests/Peers/EI, each its own process speaking JSON lines


class JsonTool:
    """One EI driver (checker.py, ssss_driver.py, vodo_oracle.py) in the tools' Python environment. It stops with the
    row: it adds itself to the row's watches, which `Row.clean` stops."""

    def __init__(self, t: Row, script: Path):
        if not NIO_PYTHON.exists():
            raise kit.SetupError(f"the tools' Python environment is missing ({NIO_PYTHON}); link .tools first")
        self.name = script.stem
        self.log_path = t.folder / f"{self.name}.stderr.log"
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
        self.process = subprocess.Popen([str(NIO_PYTHON), "-I", str(script)], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=open(self.log_path, "w"), text=True, env=env,
                                        cwd=str(t.folder), start_new_session=True)
        self.lines: "queue.Queue[str]" = queue.Queue()
        self.next_id = 0
        threading.Thread(target=self._read, daemon=True).start()
        t.watches.append(self)

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            self.lines.put(line)

    def call(self, command: str, timeout: float = 120, **args: Any) -> Dict[str, Any]:
        self.next_id += 1
        identifier = self.next_id
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps({"id": identifier, "cmd": command, "args": args}) + "\n")
        self.process.stdin.flush()
        deadline = time.monotonic() + timeout
        while True:
            left = deadline - time.monotonic()
            try:
                answer = json.loads(self.lines.get(timeout=max(left, 0.01)))
            except queue.Empty:
                tail = self.log_path.read_text()[-600:] if self.log_path.exists() else ""
                raise Fail(f"{self.name} {command} did not answer within {timeout:g} s: {tail}") from None
            if answer.get("id") == identifier:
                break
        if not answer.get("ok"):
            raise Fail(f"{self.name} {command} failed: {answer.get('error')}")
        return answer.get("result") or {}

    def stop(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
                self.process.wait(5)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()


# MARK: matrix-nio peers (copied from the D1 helper's rows_d1_d2.py, as the scout's note asks)


# A nio extension written into the row's folder and loaded by Tests/Peers/nio/peer_host.py: nio's own key export of
# every inbound Megolm session the peer holds (`AsyncClient.export_keys`, the spec's file format and cipher).
NIO_KEYS = '''
async def ext_d5_export(peer, args):
    await peer.client.export_keys(args["path"], args["passphrase"], count=int(args.get("rounds", 10000)))
    return {"sessions": [{"room_id": s.room_id, "session_id": s.id} for s in peer.client.olm.inbound_group_store]}


def register(peer):
    peer.commands["ext_d5_export"] = ext_d5_export
'''


class NioHost:
    """One nio peer host process for the row; every peer of the row lives on it, and it stops with the row."""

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
        self.count += 1
        peer = NioPeer(self, f"p{self.count}", user)
        own = self.t.folder / "nio-d5"
        own.mkdir(exist_ok=True)
        (own / "ext_d5_keys.py").write_text(NIO_KEYS)
        self.request({"peer": peer.name, "cmd": "open_peer",
                      "args": {"extensions": [str(e) for e in NIO_EXTENSIONS] + [str(own)]}}, 60)
        peer.device_id = peer.call("login", homeserver=user.base, user_id=user.user_id, password=user.password,
                                   device_name=device_name)["device_id"]
        peer.sync()
        peer.call("ext_ei_verify_drain")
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
    """One nio device; its sync is driven by the row, never by nio's own loop (the EI extensions sync by themselves)."""

    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host, self.name, self.user, self.user_id = host, name, user, user.user_id
        self.device_id = ""

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.host.request({"peer": self.name, "cmd": command, "args": args}, timeout)

    def sync(self) -> None:
        self.call("sync_once", timeout_ms=0)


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


# MARK: The window


def settings_window_of(tree: List[Dict[str, Any]]) -> Optional[str]:
    """The path of the Settings window in `tree`: the window that holds the Encryption section's Export Keys…."""
    for window in (n for n in tree if n["path"].count("/") == 0):
        prefix = window["path"] + "/"
        if any(n["path"].startswith(prefix) and "Export Keys…" in (n.get("title", "") + n.get("description", ""))
               for n in tree):
            return window["path"]
    return None


def scope_of(tree: List[Dict[str, Any]], within: str) -> Optional[str]:
    """The path a scope names in this one reading of the tree: "sheet" the first sheet, "settings" the Settings window,
    "" everything. Read afresh every time: a window that opens (macOS's password AutoFill list does, as w0) renumbers
    every window after it, so a path kept from an earlier reading can name another element."""
    if within == "sheet":
        return next((n["path"] for n in tree if n["role"] == "AXSheet"), None)
    if within == "settings":
        return settings_window_of(tree)
    return ""


def node_titled(app: kit.App, title: str, role: Optional[str] = None, within: str = "") -> Optional[Dict[str, Any]]:
    """The first element whose title or description is exactly `title` (and of `role`), inside the scope `within`."""
    tree = app.tree()
    scope = scope_of(tree, within)
    if scope is None:
        return None
    for node in tree:
        if role and node["role"] != role:
            continue
        if scope and not node["path"].startswith(scope + "/"):
            continue
        if title in (node.get("title"), node.get("description")):
            return node
    return None


def press_titled(t: Row, app: kit.App, title: str, timeout: float = 60, role: Optional[str] = None,
                 within: str = "") -> Dict[str, Any]:
    t.wait(f"“{title}” in the window, enabled", lambda: (node_titled(app, title, role, within) or {}).get("enabled"),
           timeout)
    found = node_titled(app, title, role, within)
    if found is None:
        raise Fail(f"“{title}” went away before it could be pressed")
    app.press(f"path={found['path']}")
    return found


def secure_fields_in_sheet(app: kit.App) -> List[Dict[str, Any]]:
    """Every secure field of the sheet, in tree order."""
    tree = app.tree()
    sheet = scope_of(tree, "sheet")
    return [n for n in tree if sheet and n["path"].startswith(sheet + "/") and n["subrole"] == "AXSecureTextField"]


def last_group_field(app: kit.App) -> Optional[Dict[str, Any]]:
    """The field under a shown recovery key that takes its last group, in Settings."""
    tree = app.tree()
    scope = scope_of(tree, "settings")
    for node in tree:
        if scope and not node["path"].startswith(scope + "/"):
            continue
        if node["role"] == "AXTextField" and "Last group of the key" in (node.get("title"), node.get("description"), node.get("label")):
            return node
    return None


def secure_field_in_sheet(app: kit.App) -> Optional[Dict[str, Any]]:
    tree = app.tree()
    sheet = scope_of(tree, "sheet")
    return next((n for n in tree if sheet and n["path"].startswith(sheet + "/")
                 and n["subrole"] == "AXSecureTextField"), None) if sheet else None


def sheet_path(app: kit.App) -> Optional[str]:
    """The path of the window's sheet (an input sheet of the Encryption card), if one shows."""
    return scope_of(app.tree(), "sheet")


def settings_window(app: kit.App) -> Optional[str]:
    return settings_window_of(app.tree())


def open_encryption(t: Row, app: kit.App) -> str:
    """Opens Settings › Privacy & security from the app's menu and waits for the Encryption section's groups to load.
    Returns the Settings window's path."""
    name = kit.plist_value(app.row.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")

    def pane_row() -> Optional[Dict[str, Any]]:
        tree = app.tree()
        labelled = next((n for n in tree if n["role"] == "AXRow"
                         and "Privacy & security" in (n.get("title", "") + " " + n.get("description", ""))), None)
        if labelled:
            return labelled
        # The section rows expose no label (d5.md D1): the eight panes are the list's last eight rows, in
        # SettingsPaneKind's order, and Privacy & security is the fifth of them.
        listing = next((n for n in tree if n["role"] in ("AXList", "AXTable", "AXOutline")
                        and n.get("description") == "Settings sections"), None)
        if listing is None:
            return None
        rows = [n for n in tree if n["role"] == "AXRow" and n["path"].rsplit("/", 1)[0] == listing["path"]]
        return rows[-4] if len(rows) >= 9 else None

    found = t.wait("Settings to list its sections", pane_row, 60)
    app.select(f"path={found['path']}")
    t.wait("the Privacy & security pane", lambda: steps.shows_anywhere(app, "Encryption") and steps.shows_anywhere(app, "Key backup"), 60)
    if not found.get("description") and not found.get("title"):
        t.note("Settings' section rows expose no label through Accessibility; Privacy & security was chosen as the "
               "fifth of the last eight rows")
    window = t.wait("the Encryption section with its Message keys buttons", lambda: settings_window(app), 90)
    t.wait("the Recovery group to finish loading",
           lambda: not steps.shows_anywhere(app, "Loading your recovery settings") and not steps.shows_anywhere(app, "Checking your"), 120)
    return window


def answer_password_if_asked(t: Row, app: kit.App, user: matrix.User) -> bool:
    """When an operation parks for the account password (a secure field labelled Password), types the password and
    continues in that field's window. Returns whether it was asked."""
    tree = app.tree()
    asked = next((n for n in tree if n["subrole"] == "AXSecureTextField" and any(
        "password" in (n.get(k) or "").lower() for k in ("title", "description", "placeholder"))), None)
    if asked is None:
        return False
    app.set(f"path={asked['path']}", user.password)
    window = asked["path"].split("/")[0]
    button = next((n for n in app.tree() if n["path"].startswith(window + "/") and n["role"] == "AXButton"
                   and "Continue" in (n.get("title"), n.get("description"))), None)
    if button:
        app.press(f"path={button['path']}")
    t.note("the operation asked for the account password; the row typed it and pressed Continue")
    return True


def shown_recovery_key(app: kit.App) -> Optional[str]:
    """The recovery key the status strip shows once: a static text in the key's base58 groups of four."""
    for node in app.tree():
        for key in ("value", "title", "description"):
            text = (node.get(key) or "").strip()
            if RECOVERY_KEY.match(text):
                return text
    return None


def words(node: Dict[str, Any]) -> str:
    return " ".join(node.get(k, "") for k in ("title", "description", "value") if node.get(k))


def timeline_cells(app: kit.App) -> List[Dict[str, Any]]:
    """The main window's timeline (the table labelled “Messages”, as rows_d7.py finds it): each row's cell, which
    carries the sender, time and text. Sidebar previews are never counted."""
    nodes = app.tree()
    window = next((n["path"].split("/")[0] for n in nodes if n["role"] == "AXRadioButton" and "Home" in words(n)), "")
    table = next((n for n in nodes if window and n["path"].startswith(window + "/") and n["role"] == "AXTable"
                  and n.get("description") == "Messages"), None)
    if table is None:
        return []
    return [n for n in nodes if n["path"].startswith(table["path"] + "/") and n["role"] == "AXCell" and words(n)]


def unreadable_cells(app: kit.App) -> List[Dict[str, Any]]:
    return [c for c in timeline_cells(app) if any(s in words(c) for s in UNREADABLE)]


def timeline_shows(app: kit.App, text: str) -> bool:
    return any(text in words(c) for c in timeline_cells(app))


def open_room(t: Row, app: kit.App, name: str) -> None:
    steps.wait_shows_anywhere(t, app, name, timeout=90)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 60, role="AXTextArea", label="Message")
    t.wait(f"the timeline of “{name}”", lambda: timeline_cells(app), 60)


def megolm_messages(user: matrix.User, room: str, sender: str) -> List[Dict[str, str]]:
    """`sender`'s encrypted events in `room` as nio_e2ee.py's messages file wants them."""
    return [{"room_id": room, "sender_key": e["content"]["sender_key"], "session_id": e["content"]["session_id"],
             "ciphertext": e["content"]["ciphertext"]}
            for e in events_of(user, room, sender) if e.get("type") == "m.room.encrypted"]


def unreadable_rows(app: kit.App) -> List[Dict[str, Any]]:
    """Timeline messages whose label says they cannot be read (yet). A message is an AXGroup carrying the label; the
    table's AXRow around it carries none."""
    return [n for n in app.tree() if n["role"] != "AXRow"
            and any(s in (n.get("description", "") + n.get("title", "")) for s in UNREADABLE)]


def close_settings(t: Row, app: kit.App) -> None:
    """Closes the Settings window with its own close button (never the main window's)."""
    tree = app.tree()
    window = settings_window_of(tree)
    if window is None:
        return
    button = next((n for n in tree if n["path"].startswith(window + "/") and n["role"] == "AXButton"
                   and (n["subrole"] == "AXCloseButton" or n.get("description") == "Close")
                   and "AXSheet" not in [m["role"] for m in tree if n["path"].startswith(m["path"] + "/")]), None)
    if button:
        app.press(f"path={button['path']}")
        t.wait("the Settings window to close", lambda: settings_window(app) is None, 30)


def log_leaks(t: Row, watch: kit.LogWatch, words: List[str]) -> List[str]:
    """Unified log entries of the row's own app processes, picked by process id (the log labels every test copy with
    the path of whichever copy it saw first), streamed live from before the first launch (info and debug entries live
    only in memory, so a `log show` at the end misses them), that contain any of `words`. Fails when the stream caught
    nothing of those processes, so the scan is never vacuous."""
    words = [w for w in words if w]
    pids = {app.pid for app in t.apps}
    streamed = watch.matching(lambda e: "eventMessage" in e and e.get("processID") in pids)
    t.check(len(streamed) > 0, f"the live log stream caught {len(streamed)} entries of the row's app processes "
                               f"(pids {sorted(pids)})")
    return [f"[{e.get('category')}] {e.get('eventMessage', '')[:160]}" for e in streamed
            if any(w in e.get("eventMessage", "") for w in words)]


# MARK: Outside checks


def published_device_signed(user: matrix.User, device: str) -> bool:
    """Whether the server shows `device` signed by the user's published self-signing key."""
    answer = user.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {user.user_id: []}})
    ssk = (answer.get("self_signing_keys") or {}).get(user.user_id, {}).get("keys", {})
    ssk_ids = list(ssk.keys())
    signatures = answer.get("device_keys", {}).get(user.user_id, {}).get(device, {}).get("signatures", {})
    return any(k in signatures.get(user.user_id, {}) for k in ssk_ids)


def backup_sessions(user: matrix.User, version: str) -> Dict[str, Dict[str, Any]]:
    """The backed-up sessions of every room: {room: {session id: session data}}."""
    answer = user.call("GET", f"/_matrix/client/v3/room_keys/keys?version={matrix.quote(version)}")
    return {room: data.get("sessions", {}) for room, data in answer.get("rooms", {}).items()}


def account_data(user: matrix.User, event_type: str) -> Optional[Dict[str, Any]]:
    try:
        return user.call("GET", f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/account_data/"
                                f"{matrix.quote(event_type)}")
    except matrix.MatrixError as error:
        if error.status == 404:
            return None
        raise


def open_secret(ssss: JsonTool, key: bytes, name: str, entry: Dict[str, Any]) -> Optional[bytes]:
    """The secret `entry` (one `encrypted` value of a secret's account data) holds, decrypted with `key` by the spec
    driver; None when its MAC fails."""
    opened = ssss.call("decrypt_secret", key=b64(key), name=name, iv=entry["iv"], ciphertext=entry["ciphertext"],
                       mac=entry["mac"])
    if not opened.get("accepted"):
        return None
    return unb64(unb64(opened["plaintext"]).decode("ascii"))


# MARK: The row


@row("D5", "Secret storage and recovery key; key backup create and restore; export and import keys", unlocked=True)
def d5(t: Row) -> None:
    try:
        d5_steps(t)
    except Fail:
        # Evidence for a failed run kept with --keep: what each running app's windows exposed at the failure.
        for index, app in enumerate(a for a in t.apps if a.alive()):
            (t.folder / f"failure-tree-{index}.jsonl").write_text("\n".join(json.dumps(n) for n in app.tree()))
        raise


def d5_steps(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    host = NioHost(t)
    bobs = host.open(bob, device_name="bob's nio")
    checker, ssss, vodo = JsonTool(t, EI / "checker.py"), JsonTool(t, EI / "ssss_driver.py"), JsonTool(t, EI / "vodo_oracle.py")
    nio_files = JsonTool(t, EI / "nio_e2ee.py")
    passphrase = "pass-" + secrets.token_hex(6)
    import_passphrase = "nio-" + secrets.token_hex(6)
    texts: List[str] = []
    key_material: List[str] = []

    watch = t.watch_log('process == "Fabric" AND NOT (subsystem IN {"com.apple.network", "com.apple.CFNetwork", '
                        '"com.apple.xpc", "com.apple.runningboard"})')
    app = t.launch(agent=False, extra_env=t.choose_files())
    mac = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, mac), 90)

    name = f"Backed up {secrets.token_hex(2)}"
    room = bobs.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    alice.join(room)
    t.wait("bob's nio to know the Mac's device",
           lambda: mac in bobs.call("ext_ei_nio_track", user=alice.user_id)["devices"], 90, interval=1)
    first = f"before backup {secrets.token_hex(4)}"
    texts.append(first)
    first_id = bobs.call("send_text", room=room, body=first)["event_id"]
    t.note(f"bob's nio created the encrypted “{name}”, alice joined over the API, and bob sent {first_id}")

    # Secret storage: Set Up Recovery…, the key shown once, judged against the server's account data.
    open_encryption(t, app)
    press_titled(t, app, "Set Up Recovery…", 120, role="AXButton")
    t.wait("the Set up recovery sheet", lambda: sheet_path(app), 30)
    t.check(steps.shows_anywhere(app, "Set up recovery") and steps.shows_anywhere(app, "Make a recovery key for me"),
            "Set Up Recovery… opened the sheet “Set up recovery” offering “Make a recovery key for me”")
    press_titled(t, app, "Continue", 30, role="AXButton", within="sheet")

    def key_or_password() -> Optional[str]:
        shown = shown_recovery_key(app)
        if shown:
            return shown
        answer_password_if_asked(t, app, alice)
        return None

    recovery_key = t.wait("the recovery key in the status strip", key_or_password, 180, interval=1)
    key_material += [recovery_key, recovery_key.replace(" ", "")]
    t.note(f"the window showed a recovery key in {len(recovery_key.split())} groups and "
           f"“{'Recovery is set up.' if steps.shows_anywhere(app, 'Recovery is set up.') else 'no result sentence'}”")
    decoded = ssss.call("recovery_decode", text=recovery_key)
    t.check(decoded.get("accepted"), f"the spec's recovery-key codec decodes the shown key (prefix 0x8B01, parity, "
                                     f"35 bytes): {decoded.get('error', 'accepted')}")
    default_key = unb64(decoded["key"])
    key_material += [decoded["key"], b64(default_key) + "="]

    checker.call("configure", base_url=server.url, user_id=alice.user_id, access_token=alice.token)

    def judged() -> Optional[Dict[str, Any]]:
        report = checker.call("check", keys=[decoded["key"]])
        crossing = all(report["secrets"].get(f"m.cross_signing.{u}", {}).get("matches")
                       for u in ("master", "self_signing", "user_signing"))
        return report if report.get("default_key") and crossing else None

    report = t.wait("secret storage on the server to hold the default key and the cross-signing secrets", judged, 120,
                    interval=2)
    description = account_data(alice, f"m.secret_storage.key.{report['default_key']}") or {}
    t.check(description.get("algorithm") == "m.secret_storage.v1.aes-hmac-sha2"
            and not [p for p in report["problems"] if "backup" not in p],
            f"account data: m.secret_storage.default_key names {report['default_key']} "
            f"({description.get('algorithm')}); the shown recovery key passes that key's check and opens "
            f"m.cross_signing.master, .self_signing and .user_signing, each to the private key of the published public "
            f"key (checker.py from the spec text); problems: {report['problems'] or 'none'}")
    # The key stays kept on this Mac until the person confirms they saved it: I Saved It is on only once the field under
    # the key holds its last group (DESIGN 3.14).
    saved = node_titled(app, "I Saved It", "AXButton", "settings")
    t.check(saved is not None and not saved.get("enabled"), "under the key, I Saved It is off until its last group is typed")
    last_group = t.wait("the last-group field under the key", lambda: last_group_field(app), 30)
    app.set(f"path={last_group['path']}", recovery_key.split()[-1])
    press_titled(t, app, "I Saved It", 30, role="AXButton", within="settings")
    t.wait("“Your recovery key is saved.” in the status strip", lambda: steps.shows_anywhere(app, "Your recovery key is saved."), 30)
    press_titled(t, app, "Done", 30, role="AXButton", within="settings")

    # Key backup: on, the server holds a version and the room's sessions, which open with the key from secret storage.
    def version() -> Optional[Dict[str, Any]]:
        try:
            return alice.call("GET", "/_matrix/client/v3/room_keys/version")
        except matrix.MatrixError as error:
            if error.status == 404:
                return None
            raise

    box = t.wait("the Back up message keys checkbox", lambda: node_titled(app, "Back up message keys", "AXCheckBox"), 60)
    if version() is None:
        t.check(str(box.get("value")) in ("0", ""), f"with no backup version on the server the checkbox is off "
                                                    f"(value {box.get('value')!r})")
        app.press(f"path={box['path']}")
        t.note("no backup version after Set Up Recovery; the row turned on “Back up message keys”")
    else:
        t.note("Set Up Recovery created the backup version by itself")
    backup = t.wait("a key backup version on the server", version, 120, interval=2)
    t.wait("the checkbox to show the backup on",
           lambda: str((node_titled(app, "Back up message keys", "AXCheckBox") or {}).get("value")) == "1", 60)

    second = f"after backup {secrets.token_hex(4)}"
    texts.append(second)
    second_id = bobs.call("send_text", room=room, body=second)["event_id"]
    sent = {e["event_id"]: e for e in events_of(alice, room, bob.user_id) if e["event_id"] in (first_id, second_id)}
    t.check(len(sent) == 2 and all(e.get("type") == "m.room.encrypted" for e in sent.values()),
            "the server holds both of bob's messages as m.room.encrypted")
    wanted = {e["content"]["session_id"] for e in sent.values()}
    stored = t.wait(f"the backup to hold the session(s) {sorted(wanted)} of “{name}”",
                    lambda: (lambda s: s if wanted <= set(s.get(room, {})) else None)(backup_sessions(alice, backup["version"])),
                    180, interval=2)
    report = checker.call("check", keys=[decoded["key"]])
    t.check(report.get("consistent") and (report.get("backup") or {}).get("signed_by_master")
            and report["secrets"].get("m.megolm_backup.v1", {}).get("matches"),
            f"backup version {backup['version']} ({backup.get('algorithm')}) is signed by the published master key and "
            f"m.megolm_backup.v1 in secret storage opens with the recovery key to the private key of its public key "
            f"(checker.py: consistent={report.get('consistent')}, problems {report.get('problems')})")

    backup_entry = ((account_data(alice, "m.megolm_backup.v1") or {}).get("encrypted") or {}).get(report["default_key"])
    backup_key = open_secret(ssss, default_key, "m.megolm_backup.v1", backup_entry or {}) if backup_entry else None
    t.check(backup_key is not None and len(backup_key) == 32, "the backup key comes out of secret storage with the "
                                                              "recovery key the window showed")
    key_material += [b64(backup_key), b64(backup_key) + "="]
    decryption = vodo.call("pk_decryption_new", secret=b64(backup_key))
    t.check(decryption["public_key"] == backup["auth_data"].get("public_key"),
            f"vodozemac derives the backup version's public key {decryption['public_key'][:12]}… from that key")
    opened = 0
    for event_id, event in sent.items():
        content = event["content"]
        data = stored[room][content["session_id"]]["session_data"]
        plain = vodo.call("pk_decrypt", decryption=decryption["decryption"], ciphertext=data["ciphertext"],
                          mac=data["mac"], ephemeral=data["ephemeral"])
        t.check(plain.get("accepted"), f"vodozemac's PkDecryption opens the backed-up session {content['session_id'][:10]}… "
                                       f"({plain.get('error', 'MAC good')})")
        session = json.loads(unb64(plain["plaintext"]))
        key_material.append(session.get("session_key", ""))
        inbound = vodo.call("inbound_group_import", exported=session["session_key"])
        message = vodo.call("inbound_group_decrypt", inbound=inbound["inbound"], body=content["ciphertext"])
        body = json.loads(unb64(message["plaintext"])).get("content", {}).get("body") if message.get("accepted") else None
        t.check(session.get("algorithm") == "m.megolm.v1.aes-sha2" and session.get("sender_key") == content["sender_key"]
                and inbound.get("session_id") == content["session_id"] and body in (first, second),
                f"{event_id}: the backed-up session ({session.get('algorithm')}, sender key of bob's nio) imported into "
                f"vodozemac decrypts the event the server holds to “{body}”")
        opened += 1
    t.note(f"the backup holds {sum(len(s) for s in stored.values())} session(s); {opened} decrypt bob's events")

    # Export: Export Keys… writes the file the chooser folder names; nio's importer opens it outside the app.
    press_titled(t, app, "Export Keys…", 60, role="AXButton", within="settings")
    t.wait("the Export message keys sheet", lambda: sheet_path(app), 30)
    t.check(steps.shows_anywhere(app, "Export message keys"), "Export Keys… opened the sheet “Export message keys”")
    secure = t.wait("the passphrase field of the export sheet", lambda: secure_field_in_sheet(app), 30)
    app.set(f"path={secure['path']}", passphrase)
    # A passphrase being made is typed twice (DESIGN 3.24): Repeat passphrase is the sheet's second secure field.
    repeat = t.wait("the Repeat passphrase field of the export sheet", lambda: secure_fields_in_sheet(app)[1:2] or None, 30)[0]
    app.set(f"path={repeat['path']}", passphrase)
    proceed = t.wait("Continue in the export sheet", lambda: node_titled(app, "Continue", "AXButton", within="sheet"), 30)
    t.check(not proceed.get("enabled"), "with the passphrase typed and no file chosen, Continue is disabled")
    press_titled(t, app, "Choose File…", 30, role="AXButton", within="sheet")
    t.wait("the sheet to name the chosen file fabric-room-keys.txt",
           lambda: node_titled(app, "fabric-room-keys.txt", "AXButton", within="sheet"), 30)
    press_titled(t, app, "Continue", 30, role="AXButton", within="sheet")
    exported = t.wait("the export's result in the status strip", lambda: next(
        (x for x in app.texts() if re.fullmatch(r"Exported \d+ room keys?\.", x) or "could not be read or written" in x
         or "Something went wrong" in x), None), 120)
    written = t.folder / "choose" / "fabric-room-keys.txt"
    t.check(exported.startswith("Exported ") and written.exists(),
            f"the strip says “{exported}” and the file {written.name} is in the chooser folder "
            f"({written.stat().st_size if written.exists() else 0} bytes)")
    export_copy = t.folder / "exported-by-fabric.txt"
    shutil.copy2(written, export_copy)
    lines = export_copy.read_text().strip().splitlines()
    t.check(lines[0] == "-----BEGIN MEGOLM SESSION DATA-----" and lines[-1] == "-----END MEGOLM SESSION DATA-----",
            "the file is in the spec's armour (BEGIN/END MEGOLM SESSION DATA)")
    room_messages = t.folder / "room-messages.json"
    room_messages.write_text(json.dumps(megolm_messages(alice, room, bob.user_id)))
    opened_export = nio_files.call("import_keys", path=str(export_copy), passphrase=passphrase,
                                   messages_path=str(room_messages))
    t.check(opened_export.get("accepted") and opened_export.get("decrypted") == len(sent)
            and not opened_export.get("unknown") and not opened_export.get("undecryptable"),
            f"nio's importer (Olm.import_keys_static: PBKDF2-SHA-512, AES-CTR, HMAC-SHA-256) opens the export with the "
            f"passphrase typed: {opened_export.get('count')} session(s), which decrypt {opened_export.get('decrypted')} "
            f"of bob's {len(sent)} events as the server holds them ({opened_export.get('error', 'accepted')})")
    wrong = nio_files.call("import_keys", path=str(export_copy), passphrase=passphrase + "x")
    t.check(not wrong.get("accepted"), f"with a wrong passphrase nio refuses the file ({wrong.get('error', '')[:80]})")
    press_titled(t, app, "Done", 30, role="AXButton", within="settings")
    close_settings(t, app)
    app.quit()

    # A second room whose keys only alice's first Mac (not running) was sent: neither backup nor the next Mac holds them.
    other = f"Imported {secrets.token_hex(2)}"
    room2 = bobs.call("create_room", name=other, invite=[alice.user_id], encrypted=True)["room_id"]
    alice.join(room2)
    bobs.sync()
    third = f"only in the import {secrets.token_hex(4)}"
    texts.append(third)
    third_id = bobs.call("send_text", room=room2, body=third)["event_id"]
    session2 = next(e["content"]["session_id"] for e in events_of(alice, room2, bob.user_id) if e["event_id"] == third_id)
    t.check(session2 not in backup_sessions(alice, backup["version"]).get(room2, {}),
            f"the backup holds no key of “{other}”: only alice's first Mac, which is not running, was sent it")
    nio_export = t.folder / "made-by-nio.txt"
    made = bobs.call("ext_d5_export", path=str(nio_export), passphrase=import_passphrase)
    t.check(any(x["room_id"] == room2 and x["session_id"] == session2 for x in made["sessions"]),
            f"bob's nio wrote a key export with nio's own exporter holding {len(made['sessions'])} session(s), among "
            f"them the one of “{other}”")

    # Restore: a second Mac on a fresh data folder; old messages unreadable until the recovery key.
    t.new_root()
    second_mac = t.launch(agent=False, extra_env=t.choose_files(nio_export))
    new_device = steps.sign_in(t, second_mac, server, alice)
    open_room(t, second_mac, name)
    t.wait("the old messages to show as unreadable on the new Mac", lambda: len(unreadable_cells(second_mac)) >= 2, 90)
    t.check(not any(timeline_shows(second_mac, x) for x in (first, second)),
            f"on the fresh data folder (device {new_device}) both old messages show as unreadable, their text not shown")
    open_encryption(t, second_mac)
    press_titled(t, second_mac, "Enter Recovery Key…", 120, within="settings")
    t.wait("the Enter recovery key sheet", lambda: sheet_path(second_mac), 30)
    field = t.wait("the Recovery key field", lambda: secure_field_in_sheet(second_mac), 30)
    second_mac.set(f"path={field['path']}", recovery_key)
    press_titled(t, second_mac, "Continue", 30, role="AXButton", within="sheet")
    accepted = t.wait("the result of entering the recovery key", lambda: next(
        (x for x in ("Your recovery key was accepted.", "Your backup key was accepted.", "That does not open",
                     "That is not a recovery key", "Something went wrong") if steps.shows_anywhere(second_mac, x)), None), 180)
    t.check("accepted" in accepted, f"after Enter Recovery Key… the strip says “{accepted}…”")
    signed = t.wait("the new Mac to be signed by the self-signing key on the server",
                    lambda: published_device_signed(alice, new_device), 120, interval=2)
    t.note(f"the server shows device {new_device} signed by alice's self-signing key: {bool(signed)}")
    press_titled(t, second_mac, "Done", 30, role="AXButton", within="settings")
    for text in (first, second):
        started = time.monotonic()
        t.wait(f"“{text}” in the timeline of “{name}”", lambda: timeline_shows(second_mac, text), 180)
        t.note(f"restore: the new Mac's timeline shows “{text}” {time.monotonic() - started:.1f} s after the key")
    t.check(not unreadable_cells(second_mac), f"no message of “{name}” shows as unreadable any more")

    # Import: the second room stays unreadable after the restore, until the file nio made is imported.
    open_room(t, second_mac, other)
    t.wait(f"bob's message in “{other}” to show as unreadable", lambda: unreadable_cells(second_mac), 90)
    t.check(not timeline_shows(second_mac, third), f"after the restore, “{other}” still shows bob's message as "
                                                   f"unreadable: the backup never held its key")
    open_encryption(t, second_mac)
    press_titled(t, second_mac, "Import Keys…", 60, role="AXButton", within="settings")
    t.wait("the Import message keys sheet", lambda: sheet_path(second_mac), 30)
    t.check(steps.shows_anywhere(second_mac, "Import message keys"), "Import Keys… opened the sheet “Import message keys”")
    press_titled(t, second_mac, "Choose File…", 30, role="AXButton", within="sheet")
    t.wait(f"the sheet to name the chosen file {nio_export.name}",
           lambda: node_titled(second_mac, nio_export.name, "AXButton", within="sheet"), 30)
    secure = t.wait("the passphrase field of the import sheet", lambda: secure_field_in_sheet(second_mac), 30)
    second_mac.set(f"path={secure['path']}", import_passphrase)
    press_titled(t, second_mac, "Continue", 30, role="AXButton", within="sheet")
    imported = t.wait("the import's result in the status strip", lambda: next(
        (x for x in second_mac.texts() if x.startswith("Import finished: ") or "not a key export" in x
         or "could not be read" in x or "Something went wrong" in x), None), 120)
    counted = re.match(r"Import finished: ([\d,]+) keys? imported, ([\d,]+) held until a message needs them, ([\d,]+) refused\.", imported)
    t.check(counted is not None, f"the strip says “{imported}” for nio's file of {len(made['sessions'])} session(s)")
    taken = sum(int(n.replace(",", "")) for n in counted.groups()[:2]) if counted else 0
    t.check(taken >= 1 and counted is not None and counted.group(3) == "0",
            f"the import took nio's key(s): {taken} imported or held, none refused")
    press_titled(t, second_mac, "Done", 30, role="AXButton", within="settings")
    close_settings(t, second_mac)
    started = time.monotonic()
    t.wait(f"“{third}” in the timeline of “{other}”", lambda: timeline_shows(second_mac, third), 180)
    t.check(not unreadable_cells(second_mac), f"import: the timeline of “{other}” shows “{third}” "
                                              f"{time.monotonic() - started:.1f} s after the import, nothing unreadable")

    leaks = log_leaks(t, watch, key_material + texts + [passphrase, import_passphrase, alice.password])
    t.check(not leaks, f"the unified log of the row's app processes holds none of: the recovery key, the secret-storage "
                       f"key, the backup key, the {opened} backed-up session keys, both export passphrases, the "
                       f"password or the message texts" + (f": LEAKED {leaks[:3]}" if leaks else ""))
