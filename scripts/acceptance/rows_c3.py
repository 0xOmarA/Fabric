"""C3: encrypted attachments both ways, against a matrix-nio (vodozemac) peer.

The app's side is driven only through Accessibility by process id. Every outcome is judged outside the app: the
server's own copy of each event and each upload (read with the peer user's token), nio's decryption of the events,
nio's `decrypt_attachment` over the bytes the server serves, the app's data root (the media cache must hold only
ciphertext) and its private temporary folder `TMPDIR/Fabric-<pid>/`, the one place the app writes decrypted bytes
(TemporaryPlaintextArea), where the file Quick Look shows must equal the original.

The nio peer helper (`NioHost`, `NioPeer`, `events_of`) is copied from rows_d1_d2.py (row D1's helper), with the media
extension Tests/Peers/media added so the peer uploads with nio's own `encrypt_attachment`.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import secrets
import struct
import subprocess
import threading
import time
import urllib.request
import zlib
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row

# MARK: matrix-nio peers (copied from rows_d1_d2.py, media extension added)

PEERS = kit.REPO / "Tests" / "Peers"
NIO_EXTENSIONS = [PEERS / "EI", PEERS / "sync", PEERS / "media"]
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
    """One nio device. Its sync is driven by the row (`sync`, or `wait_message`, which syncs while it waits), never by
    nio's own loop, because the EI and sync extensions sync by themselves and two syncs of one client corrupt it."""

    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host, self.name, self.user, self.user_id = host, name, user, user.user_id
        self.device_id = ""

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.host.request({"peer": self.name, "cmd": command, "args": args}, timeout)

    def sync(self) -> None:
        self.call("sync_once", timeout_ms=0)

    def messages(self, room: str) -> List[Dict[str, Any]]:
        """Room messages this peer's syncs delivered in `room`, oldest first: {event_id, sender, body, decrypted,
        source}; for an event nio decrypted, `source` is the decrypted event."""
        with self.host.lock:
            return [e["data"] for e in self.host.events if e.get("peer") == self.name and e["event"] == "room_message"
                    and e["data"].get("room_id") == room]

    def wait_message(self, t: Row, room: str, match: Callable[[Dict[str, Any]], bool], what: str,
                     timeout: float = 60) -> Dict[str, Any]:
        def found() -> Optional[Dict[str, Any]]:
            hit = next((m for m in self.messages(room) if match(m)), None)
            if hit is None:
                self.sync()
                hit = next((m for m in self.messages(room) if match(m)), None)
            return hit
        return t.wait(what, found, timeout, interval=0.5)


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


# MARK: Media, judged outside the app


def png(width: int, height: int, seed: bytes) -> bytes:
    """A valid RGB PNG of `width` x `height` whose pixels depend on `seed`: every run's picture is new bytes."""
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            rows += bytes(((x * 7 + seed[0]) & 255, (y * 5 + seed[1]) & 255, ((x ^ y) + seed[2]) & 255))
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes(rows), 6)) + chunk(b"IEND", b"")


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def is_picture(data: bytes) -> bool:
    """Whether `data` starts like a PNG, JPEG, HEIC/AVIF, GIF, TIFF or WebP file."""
    return (data.startswith(b"\x89PNG") or data.startswith(b"\xff\xd8\xff") or data[4:8] == b"ftyp"
            or data.startswith(b"GIF8") or data[:4] in (b"II*\x00", b"MM\x00*") or data[8:12] == b"WEBP")


def download(user: matrix.User, mxc: str) -> bytes:
    """The bytes the server serves for `mxc` on the authenticated media endpoint, with `user`'s token."""
    if not mxc.startswith("mxc://"):
        raise Fail(f"{mxc!r} is not an mxc URI")
    server, _, media = mxc[len("mxc://"):].partition("/")
    path = f"/_matrix/client/v1/media/download/{matrix.quote(server)}/{matrix.quote(media)}"
    request = urllib.request.Request(user.base + path)
    request.add_header("Authorization", "Bearer " + user.token)
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


DECRYPT = """
import base64, json, sys
from nio.crypto.attachments import decrypt_attachment
spec = json.loads(sys.stdin.readline())
data = base64.b64decode(spec["ciphertext"])
try:
    plain = decrypt_attachment(data, spec["key"]["k"], spec["hashes"]["sha256"], spec["iv"])
    print(json.dumps({"ok": True, "plain": base64.b64encode(plain).decode()}))
except Exception as error:
    print(json.dumps({"ok": False, "error": f"{type(error).__name__}: {error}"}))
"""


def nio_decrypt(ciphertext: bytes, encrypted_file: Dict[str, Any]) -> bytes:
    """`ciphertext` decrypted by nio's `decrypt_attachment` (AES-256-CTR, SHA-256 checked first) with the key, iv and
    hash of an `EncryptedFile`; Fail with nio's reason when it refuses."""
    spec = {"ciphertext": base64.b64encode(ciphertext).decode(), "key": encrypted_file.get("key", {}),
            "hashes": encrypted_file.get("hashes", {}), "iv": encrypted_file.get("iv", "")}
    result = subprocess.run([str(NIO_PYTHON), "-I", "-c", DECRYPT], input=json.dumps(spec) + "\n", capture_output=True,
                            text=True, timeout=60)
    try:
        answer = json.loads(result.stdout.strip().splitlines()[-1])
    except (IndexError, json.JSONDecodeError):
        raise Fail(f"nio decrypt_attachment did not answer: {result.stderr[-400:]}") from None
    if not answer.get("ok"):
        raise Fail(f"nio decrypt_attachment refused the file: {answer.get('error')}")
    return base64.b64decode(answer["plain"])


def encrypted_file_problems(name: str, encrypted: Any) -> List[str]:
    """What is missing from an `EncryptedFile` (spec: url, key A256CTR JWK, iv, hashes.sha256, v2)."""
    if not isinstance(encrypted, dict):
        return [f"{name} is not an EncryptedFile object ({encrypted!r:.80})"]
    problems = []
    key = encrypted.get("key", {})
    if not str(encrypted.get("url", "")).startswith("mxc://"):
        problems.append(f"{name}.url is not an mxc URI")
    if key.get("alg") != "A256CTR" or key.get("kty") != "oct" or not key.get("k") or key.get("ext") is not True:
        problems.append(f"{name}.key is not an A256CTR JWK ({ {k: key.get(k) for k in ('alg', 'kty', 'ext')} })")
    if not encrypted.get("iv") or not encrypted.get("hashes", {}).get("sha256") or encrypted.get("v") != "v2":
        problems.append(f"{name} lacks iv, hashes.sha256 or v2")
    return problems


def files_holding(folder: Path, digests: Dict[str, str]) -> Dict[str, List[str]]:
    """For each named sha256 in `digests`, the files under `folder` whose whole content has that digest."""
    found: Dict[str, List[str]] = {name: [] for name in digests}
    wanted = {digest: name for name, digest in digests.items()}
    if not folder.exists():
        return found
    for path in folder.rglob("*"):
        try:
            if not path.is_file() or path.is_symlink() or path.stat().st_size > 64 * 1024 * 1024:
                continue
            digest = sha(path.read_bytes())
        except OSError:
            continue
        if digest in wanted:
            found[wanted[digest]].append(str(path))
    return found


def files_containing(folder: Path, needles: Dict[str, bytes]) -> Dict[str, List[str]]:
    """For each named byte string, the files under `folder` that contain it anywhere (a plaintext copy inside a
    database or a larger file)."""
    found: Dict[str, List[str]] = {name: [] for name in needles}
    if not folder.exists():
        return found
    for path in folder.rglob("*"):
        try:
            if not path.is_file() or path.is_symlink() or path.stat().st_size > 256 * 1024 * 1024:
                continue
            data = path.read_bytes()
        except OSError:
            continue
        for name, needle in needles.items():
            if needle in data:
                found[name].append(str(path))
    return found


def plaintext_area(pid: int) -> Path:
    """`TMPDIR/Fabric-<pid>/` of the app process: the only folder the app writes decrypted attachment bytes to."""
    temporary = kit.run(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"]).stdout.strip()
    return Path(temporary) / f"Fabric-{pid}"


# MARK: Window


def media_rows(app: kit.App, text: str) -> List[Dict[str, Any]]:
    """Timeline rows whose label names `text` (an attachment's file name)."""
    return [n for n in app.tree() if n["role"] == "AXRow" and text in (n.get("description", "") + n.get("title", ""))]


def open_actions(node: Dict[str, Any]) -> List[str]:
    """The actions of a row that could open its attachment: AXPress, or a custom action named Open, Quick Look, View
    or Download."""
    found = []
    for action in node.get("actions", []) or []:
        name = action.split("\n")[0].removeprefix("Name:")
        if action == "AXPress" or any(word in name for word in ("Open", "Quick Look", "View", "Download", "Preview")):
            found.append(action)
    return found


def open_attachment(t: Row, app: kit.App, name: str) -> Optional[str]:
    """Opens the attachment row named `name` through Accessibility; returns how, or None when the row offers no way
    (no AXPress, no Open-like custom action): a VoiceOver user could not open it either."""
    rows = media_rows(app, name)
    if not rows:
        return None
    for action in open_actions(rows[0]):
        app.ax("action", f"path={rows[0]['path']}", action, check=False)
        return action.split("\n")[0]
    return None


def choose_files_in_open_panel(t: Row, app: kit.App, folder: Path, names: List[str]) -> str:
    """Chooses `names` of `folder` through the composer's Add > Files… and the system open panel, driven only through
    Accessibility by the app's pid: no keystroke and no click. The panel starts in `folder` because the row wrote the
    instance identity's own NSNavLastRootDirectory before launch. Returns how it went; Fail when the panel cannot be
    driven so."""
    app.press("role=AXButton;exact=Add")
    item = t.wait("the Add menu's Files… item", lambda: app.find(role="AXMenuItem", exact="Files…"), 15)
    app.press(f"path={item['path']}")
    sheet = t.wait("the open panel as a sheet on the window",
                   lambda: next((n for n in app.tree() if n["role"] == "AXSheet"), None), 30)
    chosen = []
    for name in names:
        cell = t.wait(f"“{name}” in the open panel", lambda: next(
            (n for n in app.tree() if n["path"].startswith(sheet["path"] + "/") and n["role"] in ("AXCell", "AXRow",
             "AXStaticText", "AXTextField") and name in (n.get("value", "") + n.get("title", "") + n.get("description", ""))),
            None), 20)
        app.select(f"path={cell['path']}")
        chosen.append(name)
    app.press("role=AXButton;exact=Open")
    return f"chose {chosen} in the open panel through Accessibility"


# MARK: The row


@row("C3", "Encrypted attachments both ways", unlocked=True)
def c3(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    nio = NioHost(t).open(bob)
    folder = t.folder / "attachments"
    folder.mkdir()
    tag = secrets.token_hex(3)
    # What the app will send: a picture large enough to warrant a thumbnail, and a file.
    my_picture = folder / f"mac-picture-{tag}.png"
    my_picture.write_bytes(png(1600, 1200, secrets.token_bytes(3)))
    my_file = folder / f"mac-notes-{tag}.txt"
    my_file.write_bytes(f"notes from the Mac {secrets.token_hex(16)}\n".encode() * 64)
    # What the peer will send.
    peer_picture = folder / f"peer-picture-{tag}.png"
    peer_picture.write_bytes(png(1280, 960, secrets.token_bytes(3)))
    peer_thumb = folder / f"peer-thumb-{tag}.png"
    peer_thumb.write_bytes(png(320, 240, secrets.token_bytes(3)))
    peer_file = folder / f"peer-report-{tag}.txt"
    peer_file.write_bytes(f"report from nio {secrets.token_hex(16)}\n".encode() * 64)

    identity = t.identity
    kit.run(["/usr/bin/defaults", "write", identity, "NSNavLastRootDirectory", str(folder)], check=False)
    app = t.launch(agent=False)
    try:
        body(t, app, server, alice, bob, nio, folder, my_picture, my_file, peer_picture, peer_thumb, peer_file)
    finally:
        kit.run(["/usr/bin/defaults", "delete", identity, "NSNavLastRootDirectory"], check=False)


def body(t: Row, app: kit.App, server: kit.Server, alice: matrix.User, bob: matrix.User, nio: NioPeer, folder: Path,
         my_picture: Path, my_file: Path, peer_picture: Path, peer_thumb: Path, peer_file: Path) -> None:
    problems: List[str] = []
    device = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    name = f"Encrypted files {secrets.token_hex(2)}"
    room = nio.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    steps.wait_shows(t, app, name, timeout=60)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the Accept button of “{name}”", 30, role="AXButton", exact="Accept")
    app.press("role=AXButton;exact=Accept")
    t.wait(f"alice's membership in “{name}” to be join", lambda: bob.membership(room, alice.user_id) == "join", 30)
    app.wait_for(f"the composer of “{name}”", 30, role="AXTextArea", label="Message")
    t.wait("bob's nio to know the Mac's device",
           lambda: device in nio.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)
    t.note(f"bob's nio created the encrypted room “{name}”; the window accepted the invitation")

    # nio -> Mac: an encrypted picture with an encrypted thumbnail, and an encrypted file.
    uploads = {}
    for path in (peer_picture, peer_thumb, peer_file):
        uploads[path] = nio.call("ext_media_upload", path=str(path), encrypt=True)["file"]
    picture_content = {"msgtype": "m.image", "body": peer_picture.name, "file": uploads[peer_picture],
                       "info": {"mimetype": "image/png", "size": peer_picture.stat().st_size, "w": 1280, "h": 960,
                                "thumbnail_file": uploads[peer_thumb],
                                "thumbnail_info": {"mimetype": "image/png", "size": peer_thumb.stat().st_size,
                                                   "w": 320, "h": 240}}}
    file_content = {"msgtype": "m.file", "body": peer_file.name, "file": uploads[peer_file],
                    "info": {"mimetype": "text/plain", "size": peer_file.stat().st_size}}
    sent_picture = nio.call("send_event", room=room, type="m.room.message", content=picture_content)["event_id"]
    sent_file = nio.call("send_event", room=room, type="m.room.message", content=file_content)["event_id"]
    held = {e["event_id"]: e for e in events_of(alice, room, bob.user_id)}
    t.check(all(held.get(e, {}).get("type") == "m.room.encrypted" for e in (sent_picture, sent_file)),
            f"nio -> Mac: the server holds nio's picture {sent_picture} and file {sent_file} as m.room.encrypted")
    ciphertexts = {path: download(alice, uploads[path]["url"]) for path in uploads}

    for path in (peer_picture, peer_file):
        try:
            took = steps.wait_shows(t, app, path.name, timeout=60)
            t.note(f"the window shows a row for nio's “{path.name}” {took:.1f} s after it was sent")
        except Fail as failure:
            problems.append(f"nio -> Mac: {failure}")
    cache_hits = t.wait("the app to fetch the encrypted picture or its thumbnail into its media cache", lambda: (
        lambda hits: hits if hits["picture"] or hits["thumbnail"] else None)(
        files_holding(t.root, {"picture": sha(ciphertexts[peer_picture]), "thumbnail": sha(ciphertexts[peer_thumb])})),
        60) if not problems else {"picture": [], "thumbnail": []}
    if cache_hits["picture"] or cache_hits["thumbnail"]:
        t.note(f"the app's media cache holds the served ciphertext of nio's picture ({len(cache_hits['picture'])} "
               f"file(s)) and of its encrypted thumbnail ({len(cache_hits['thumbnail'])} file(s))")
    unreadable = [n.get("description", "") for n in app.tree() if n["role"] == "AXRow"
                  and any(w in n.get("description", "") for w in ("Unable to decrypt", "Waiting for this message"))]
    if unreadable:
        problems.append(f"nio -> Mac: the window shows unreadable rows {unreadable[:2]}")

    for path in (peer_file, peer_picture):
        how = open_attachment(t, app, path.name)
        if how is None:
            row_node = (media_rows(app, path.name) or [{}])[0]
            problems.append(f"nio -> Mac: the row of “{path.name}” offers no way to open it through Accessibility "
                            f"(label “{row_node.get('description', '')[:80]}”, actions {row_node.get('actions')})")
            continue
        area = plaintext_area(app.pid)
        try:
            opened = t.wait(f"the decrypted “{path.name}” in the app's private folder {area}",
                            lambda: files_holding(area, {"original": sha(path.read_bytes())})["original"], 60)
            t.note(f"nio -> Mac: {how} on “{path.name}”: the app wrote the original bytes (sha256 equal) to "
                   f"{len(opened)} private file(s) in {area}")
        except Fail as failure:
            problems.append(f"nio -> Mac: {how} on “{path.name}”: {failure}")
    leaked = files_containing(t.root, {p.name: p.read_bytes()[:4096] for p in (peer_picture, peer_thumb, peer_file)})
    leaked = {k: v for k, v in leaked.items() if v}
    if leaked:
        problems.append(f"nio -> Mac: plaintext of nio's attachments under the app's data root: {leaked}")
    else:
        t.note("nothing under the app's data root holds plaintext of nio's picture, thumbnail or file")

    # Mac -> nio: the window sends a picture and a file.
    try:
        how = choose_files_in_open_panel(t, app, folder, [my_picture.name, my_file.name])
        t.note(how)
        app.wait_for("the attachment chips", 30, role="AXButton", exact="Remove")
        app.press("role=AXButton;exact=Send")
    except Fail as failure:
        problems.append(f"Mac -> nio: the composer could not be given a file without keystrokes: {failure}")
        t.check(not problems, "; ".join(problems))
        return
    for path, msgtype in ((my_picture, "m.image"), (my_file, "m.file")):
        got = nio.wait_message(t, room, lambda m: m.get("body") == path.name, f"bob's nio to decrypt the Mac's “{path.name}”", 120)
        content = got.get("source", {}).get("content", {})
        event = next((e for e in events_of(bob, room, alice.user_id) if e.get("event_id") == got.get("event_id")), {})
        original = path.read_bytes()
        found = [f"event {got.get('event_id')}"]
        if event.get("type") != "m.room.encrypted" or path.name in json.dumps(event):
            problems.append(f"Mac -> nio: the server holds “{path.name}” as {event.get('type')}, not only ciphertext")
        if not got.get("decrypted") or content.get("msgtype") != msgtype:
            problems.append(f"Mac -> nio: nio got “{path.name}” decrypted={got.get('decrypted')} as {content.get('msgtype')}")
        problems += [f"Mac -> nio: “{path.name}”: {p}" for p in encrypted_file_problems("file", content.get("file"))]
        if "url" in content:
            problems.append(f"Mac -> nio: “{path.name}” also carries a plain url {content['url']}")
        if isinstance(content.get("file"), dict) and content["file"].get("url"):
            served = download(bob, content["file"]["url"])
            if served == original or original[:64] in served:
                problems.append(f"Mac -> nio: the server serves “{path.name}” in clear")
            elif nio_decrypt(served, content["file"]) != original:
                problems.append(f"Mac -> nio: nio decrypted “{path.name}” to bytes that differ from the original")
            else:
                found.append(f"server holds {len(served)} B of ciphertext, nio decrypts it to the original")
        info = content.get("info", {})
        if msgtype == "m.image":
            if "thumbnail_url" in info:
                problems.append(f"Mac -> nio: the encrypted picture's thumbnail is in clear ({info['thumbnail_url']})")
            if "thumbnail_file" in info:
                problems += [f"Mac -> nio: thumbnail: {p}" for p in encrypted_file_problems("thumbnail_file", info["thumbnail_file"])]
                served = download(bob, info["thumbnail_file"].get("url", ""))
                plain = nio_decrypt(served, info["thumbnail_file"])
                if is_picture(served) or not is_picture(plain):
                    problems.append("Mac -> nio: the thumbnail's served bytes are a picture, or decrypt to none")
                else:
                    found.append(f"its thumbnail is encrypted ({len(served)} B served, decrypts to a {len(plain)} B picture)")
            else:
                found.append("it carries no thumbnail")
        t.note(f"Mac -> nio: “{path.name}”: " + "; ".join(found))
    leaks = [f"[{e.get('category')}] {e.get('eventMessage', '')[:160]}" for e in t.log(f"processID == {app.pid}")
             if any(w in e.get("eventMessage", "") for w in (alice.password, my_file.read_text()[:40],
                                                               peer_file.read_text()[:40]))]
    if leaks:
        problems.append(f"the app's unified log holds file contents or alice's password: {leaks[:3]}")
    t.check(not problems, "; ".join(problems))
