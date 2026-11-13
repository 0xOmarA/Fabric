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


def png_pixels(data: bytes) -> tuple:
    """(width, height, RGBA bytes) of an 8-bit, non-interlaced PNG, decoded here (zlib and the five PNG filters), so
    two PNGs are compared as pictures without the ImageIO the app writes them with. Fail for anything else."""
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise Fail(f"not a PNG (starts {data[:8]!r})")
    position, header, compressed = 8, None, bytearray()
    while position < len(data):
        length, kind = struct.unpack(">I4s", data[position:position + 8])
        body = data[position + 8:position + 8 + length]
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            compressed += body
        position += 12 + length
    if header is None:
        raise Fail("a PNG without IHDR")
    width, height, depth, colour, _, _, interlace = header
    channels = {0: 1, 2: 3, 4: 2, 6: 4}.get(colour)
    if depth != 8 or interlace != 0 or channels is None:
        raise Fail(f"a PNG this check does not decode (depth {depth}, colour type {colour}, interlace {interlace})")
    raw, stride, previous, out = zlib.decompress(bytes(compressed)), width * channels, bytearray(width * channels), bytearray()
    for y in range(height):
        start = y * (stride + 1)
        kind, line = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        for i in range(stride):
            left = line[i - channels] if i >= channels else 0
            up, corner = previous[i], previous[i - channels] if i >= channels else 0
            if kind == 1:
                line[i] = (line[i] + left) & 255
            elif kind == 2:
                line[i] = (line[i] + up) & 255
            elif kind == 3:
                line[i] = (line[i] + (left + up) // 2) & 255
            elif kind == 4:
                guess = left + up - corner
                pa, pb, pc = abs(guess - left), abs(guess - up), abs(guess - corner)
                line[i] = (line[i] + (left if pa <= pb and pa <= pc else up if pb <= pc else corner)) & 255
        previous = line
        for x in range(width):
            px = line[x * channels:(x + 1) * channels]
            out += {1: lambda v: bytes((v[0], v[0], v[0], 255)), 2: lambda v: bytes((v[0], v[0], v[0], v[1])),
                    3: lambda v: bytes((*v, 255)), 4: bytes}[channels](px)
    return width, height, bytes(out)


def same_picture(sent: bytes, original: bytes) -> str:
    """Empty when `sent` shows the same picture as `original` (same size, every pixel equal); otherwise how not."""
    try:
        w1, h1, a = png_pixels(original)
        w2, h2, b = png_pixels(sent)
    except Fail as failure:
        return str(failure)
    if (w1, h1) != (w2, h2):
        return f"{w2}x{h2}, not {w1}x{h1}"
    differing = sum(1 for i in range(0, len(a), 4) if a[i:i + 4] != b[i:i + 4])
    return f"{differing} of {w1 * h1} pixels differ" if differing else ""


# MARK: Window


def keep_tree(t: Row, app: kit.App, stage: str) -> List[Dict[str, Any]]:
    """Writes what the window exposes at `stage` into the row's folder (kept with --keep), for the defect file."""
    tree = app.tree()
    (t.folder / f"tree-{stage}.jsonl").write_text("\n".join(json.dumps(n) for n in tree) + "\n")
    return tree


def message_cells(app: kit.App, *words: str) -> List[Dict[str, Any]]:
    """The timeline's message cells (AXCell of the "Messages" table) whose label holds every one of `words`. The app
    labels a picture "<sender>, <time>, Photo" without its name, and a file "<sender>, <time>, File: <name>"."""
    return [n for n in app.tree() if n["role"] == "AXCell" and all(w in n.get("description", "") for w in words)]


def action_names(node: Dict[str, Any]) -> List[str]:
    return [a.split("\n")[0].removeprefix("Name:") for a in node.get("actions", []) or []]


OPENING = ("Open", "Quick Look", "View", "Preview", "Download", "Show")


def open_action(node: Dict[str, Any]) -> Optional[str]:
    """The action of a message cell that would open its attachment (AXPress, or a custom action whose name starts
    with Open, Quick Look, View (not View Source), Preview, Download or Show); None when it offers none."""
    for raw in node.get("actions", []) or []:
        name = raw.split("\n")[0].removeprefix("Name:")
        if raw == "AXPress" or (name.startswith(OPENING) and name != "View Source"):
            return raw
    return None


def press_named_action(t: Row, app: kit.App, name: str, what: str, timeout: float = 60,
                       within: Optional[str] = None) -> str:
    """Performs the first element's action called `name` (a button titled so, or a custom action of that name), only
    among the element at path `within` and its children when given."""
    def target() -> Optional[tuple]:
        for node in app.tree():
            if within and node["path"] != within and not node["path"].startswith(within + "/"):
                continue
            if node["role"] == "AXButton" and name in (node.get("title"), node.get("description")):
                return node["path"], "AXPress"
            for raw in node.get("actions", []) or []:
                if raw.split("\n")[0].removeprefix("Name:") == name:
                    return node["path"], raw
        return None
    path, action = t.wait(what, target, timeout)
    app.ax("action", f"path={path}", action)
    return f"{action.split(chr(10))[0]} on {path}"


def after_send_as_file(t: Row, app: kit.App, nio: NioPeer, bob: matrix.User, alice: matrix.User, room: str) -> str:
    """What the independent sides saw when no file message reached nio: the Mac's events on the server, nio's events
    it could not decrypt, the window's own row and the app's error and fault log entries (searched here, never in the
    log predicate)."""
    held = [(e.get("event_id"), e.get("type"), e.get("content", {}).get("session_id"), e.get("content", {}).get("device_id"))
            for e in events_of(bob, room, alice.user_id)]
    nio.sync()
    with nio.host.lock:
        undecryptable = [(e["data"].get("event_id"), e["data"].get("source", {}).get("content", {}).get("session_id"))
                         for e in nio.host.events if e.get("peer") == nio.name and e["event"] == "undecryptable"]
        to_device = [(e["data"].get("sender"), e["data"].get("sender_device"), e["data"].get("event_type"),
                      e["data"].get("encrypted"), e["data"].get("content", {}).get("session_id"))
                     for e in nio.host.events if e.get("peer") == nio.name and e["event"] == "to_device"]
    keys = nio.call("ext_ei_nio_track", user=alice.user_id)
    tree = keep_tree(t, app, "after-send-as-file")
    own = [n["description"][:120] for n in tree if n["role"] == "AXCell" and "alice" in n.get("description", "")]
    errors = [f"[{e.get('category')}] {e.get('eventMessage', '')[:200]}" for e in t.log(f"processID == {app.pid}")
              if e.get("messageType") in ("Error", "Fault")]
    return (f"the server holds the Mac's events (id, type, megolm session, sending device) {held}; nio could not "
            f"decrypt (id, session) {undecryptable}; the to-device events nio's syncs delivered (sender, device, type, "
            f"Olm, session) {to_device}; nio knows alice's devices {keys.get('devices')}; the window's own rows "
            f"{own[-3:]}; the app's error and fault log entries {errors[-6:]}")


MediaSends_pasted = "Pasted Text.txt"  # the name the app gives text it sends as a file (MediaSends.pastedTextName)


def attach(t: Row, app: kit.App, item: str, name: str) -> None:
    """Opens the composer's Add menu and picks `item` (Photos… or Files…); the suite's chooser answers with the file
    the row put there, which must then show as an attachment chip. Add's press returns AXError -25204 while its menu
    tracks, so that answer is not a failure; the menu's item is pressed by its own path."""
    app.ax("press", "role=AXButton;exact=Add", check=False)
    menu_item = t.wait(f"the Add menu's {item} item", lambda: app.find(role="AXMenuItem", exact=item), 20)
    pressed = app.ax("press", f"path={menu_item['path']}", check=False)
    try:
        t.wait(f"the attachment chip of “{name}” (an element naming it, or its Remove button)",
               lambda: app.find(label=name) or app.find(role="AXButton", label="Remove"), 60)
    except Fail as failure:
        tree = keep_tree(t, app, f"after-add-{item.rstrip('…').lower()}")
        menus = [f"{n['role']} {n.get('title') or n.get('description')}" for n in tree
                 if n["role"] in ("AXMenu", "AXMenuItem", "AXSheet")]
        raise Fail(f"{failure}; pressing {menu_item['path']} {item} answered “{(pressed.stdout + pressed.stderr).strip()[:120]}” "
                   f"(exit {pressed.returncode}); the window now holds {menus or 'no menu or sheet'}") from None


def check_sent(t: Row, app: kit.App, nio: NioPeer, bob: matrix.User, alice: matrix.User, room: str, msgtype: str,
               body: str, original: bytes, problems: List[str]) -> Optional[str]:
    """Judges the Mac's `msgtype` message named `body` from outside: nio decrypts the event, the server holds only
    m.room.encrypted, its `file` is an EncryptedFile whose served bytes differ from `original` and decrypt (nio) to it,
    and a thumbnail, if any, is encrypted too. Adds what is wrong to `problems`; returns the file key, so the log
    check can look for it."""
    try:
        got = nio.wait_message(t, room, lambda m: m.get("sender") == alice.user_id and m.get("decrypted")
                               and m.get("source", {}).get("content", {}).get("msgtype") == msgtype
                               and m.get("body") == body, f"bob's nio to decrypt the Mac's {msgtype} “{body}”", 180)
    except Fail as failure:
        problems.append(f"Mac -> nio: {failure}; {after_send_as_file(t, app, nio, bob, alice, room)}")
        return None
    content = got.get("source", {}).get("content", {})
    event = next((e for e in events_of(bob, room, alice.user_id) if e.get("event_id") == got.get("event_id")), {})
    found = [f"{msgtype} {got.get('event_id')} “{body}”"]
    if event.get("type") != "m.room.encrypted" or body in json.dumps(event):
        problems.append(f"Mac -> nio: the server holds “{body}” as {event.get('type')}, not only ciphertext")
    else:
        found.append("the server holds m.room.encrypted with no trace of its name")
    problems.extend(f"Mac -> nio: “{body}”: {p}" for p in encrypted_file_problems("file", content.get("file")))
    if "url" in content:
        problems.append(f"Mac -> nio: “{body}” also carries a plain url {content['url']}")
    encrypted = content.get("file") if isinstance(content.get("file"), dict) else {}
    if encrypted.get("url"):
        served = download(bob, encrypted["url"])
        if served == original or original[:64] in served:
            problems.append(f"Mac -> nio: the server serves “{body}” in clear")
        else:
            plain = nio_decrypt(served, encrypted)
            if plain == original:
                found.append(f"the server serves {len(served)} B of ciphertext that nio decrypts to the original")
            elif msgtype == "m.image":
                # Fabric rewrites every still picture without its GPS metadata (ImageRewriter, ES 1.5.7), so the
                # bytes differ by design; the picture itself must not.
                (t.folder / f"received-{body}").write_bytes(plain)
                differs = same_picture(plain, original)
                if differs:
                    problems.append(f"Mac -> nio: nio decrypted “{body}” to a picture that is not the original: {differs} "
                                    f"({len(plain)} B, kept as received-{body})")
                else:
                    found.append(f"the server serves {len(served)} B of ciphertext; nio decrypts it to {len(plain)} B "
                                 f"(the original is {len(original)} B: rewritten without location metadata by design) "
                                 f"that show the original picture, every pixel equal")
            else:
                problems.append(f"Mac -> nio: nio decrypted “{body}” to {len(plain)} B that differ from the "
                                f"{len(original)} B original")
    info = content.get("info", {})
    if "thumbnail_url" in info:
        problems.append(f"Mac -> nio: the thumbnail of “{body}” is in clear ({info['thumbnail_url']})")
    if "thumbnail_file" in info:
        problems.extend(f"Mac -> nio: “{body}” thumbnail: {p}"
                        for p in encrypted_file_problems("thumbnail_file", info["thumbnail_file"]))
        served = download(bob, info["thumbnail_file"].get("url", ""))
        plain = nio_decrypt(served, info["thumbnail_file"])
        if is_picture(served) or not is_picture(plain):
            problems.append(f"Mac -> nio: the thumbnail of “{body}” is served as a picture, or decrypts to none")
        else:
            found.append(f"its thumbnail is encrypted ({len(served)} B served, decrypts to a {len(plain)} B picture)")
    elif msgtype == "m.image":
        found.append("it carries no thumbnail")
    t.note("Mac -> nio: " + "; ".join(found))
    return encrypted.get("key", {}).get("k")


# MARK: The row


@row("C3", "Encrypted attachments both ways", unlocked=True)
def c3(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    nio = NioHost(t).open(bob)
    # Fabric shares room keys only with devices their owner signed (row D6): bob's nio publishes a cross-signing
    # identity and signs its own device before the Mac signs in, with the EI driver (Tests/Peers/EI).
    identity = nio.call("ext_ei_verify_identity", password=bob.password)
    t.note(f"bob's nio device {nio.device_id} published his cross-signing identity (master {identity['master'][:8]}…) "
           f"and signed itself")
    folder = t.folder / "attachments"
    folder.mkdir()
    tag = secrets.token_hex(3)
    peer_picture = folder / f"peer-picture-{tag}.png"
    peer_picture.write_bytes(png(1280, 960, secrets.token_bytes(3)))
    peer_thumb = folder / f"peer-thumb-{tag}.png"
    peer_thumb.write_bytes(png(320, 240, secrets.token_bytes(3)))
    peer_file = folder / f"peer-report-{tag}.txt"
    peer_file.write_bytes(f"report from nio {secrets.token_hex(16)}\n".encode() * 64)
    # Text too long for one event (tuwunel refuses a PDU over 65535 bytes), which the app sends as a file.
    long_text = "\n".join(f"line {i} of the long note {secrets.token_hex(12)}" for i in range(1500))

    my_picture = folder / f"mac-picture-{tag}.png"
    my_picture.write_bytes(png(1280, 960, secrets.token_bytes(3)))
    my_file = folder / f"mac-notes-{tag}.txt"
    my_file.write_bytes(f"notes from the Mac {secrets.token_hex(16)}\n".encode() * 64)

    app = t.launch(agent=False, extra_env=t.choose_files())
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
    uploads = {path: nio.call("ext_media_upload", path=str(path), encrypt=True)["file"]
               for path in (peer_picture, peer_thumb, peer_file)}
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
    sender = bob.localpart
    picture_cell = t.wait("the window's row of nio's picture (“…, Photo”)", lambda: message_cells(app, sender, "Photo"), 60)
    file_cell = t.wait(f"the window's row of nio's file (“File: {peer_file.name}”)",
                       lambda: message_cells(app, sender, "File:", peer_file.name), 60)
    t.note(f"the window shows nio's picture as “{picture_cell[0]['description']}” and its file as "
           f"“{file_cell[0]['description']}”")
    hits = t.wait("the app to fetch nio's encrypted picture or its encrypted thumbnail into its media cache",
                  lambda: (lambda h: h if h["picture"] or h["thumbnail"] else None)(files_holding(
                      t.root, {"picture": sha(ciphertexts[peer_picture]), "thumbnail": sha(ciphertexts[peer_thumb])})),
                  60)
    t.note(f"the app's media cache holds the served ciphertext of nio's picture ({len(hits['picture'])} file(s)) and "
           f"of its encrypted thumbnail ({len(hits['thumbnail'])} file(s)), byte for byte as the server serves them")
    tree = keep_tree(t, app, "received")
    unreadable = [n["description"] for n in tree if n["role"] == "AXCell"
                  and any(w in n.get("description", "") for w in ("Unable to decrypt", "Waiting for this message"))]
    if unreadable:
        problems.append(f"nio -> Mac: the window shows unreadable rows {unreadable[:2]}")

    for path, words in ((peer_file, ("File:", peer_file.name)), (peer_picture, ("Photo",))):
        cell = (message_cells(app, sender, *words) or [{}])[0]
        action = open_action(cell)
        if action is None:
            problems.append(f"nio -> Mac: the row “{cell.get('description', '')}” offers no way to open its attachment "
                            f"through Accessibility (its actions: {', '.join(dict.fromkeys(action_names(cell)))})")
            continue
        app.ax("action", f"path={cell['path']}", action, check=False)
        area = plaintext_area(app.pid)
        try:
            opened = t.wait(f"the decrypted “{path.name}” in the app's private folder {area}",
                            lambda: files_holding(area, {"original": sha(path.read_bytes())})["original"], 60)
            t.note(f"nio -> Mac: {action.split(chr(10))[0]} on “{cell['description']}”: the app wrote the original "
                   f"bytes (sha256 equal) to {len(opened)} private file(s) in {area}")
        except Fail as failure:
            problems.append(f"nio -> Mac: {action.split(chr(10))[0]} on “{cell['description']}”: {failure}")
    leaked = {k: v for k, v in files_containing(t.root, {p.name: p.read_bytes()[:4096]
                                                         for p in (peer_picture, peer_thumb, peer_file)}).items() if v}
    if leaked:
        problems.append(f"nio -> Mac: plaintext of nio's attachments under the app's data root: {leaked}")
    else:
        t.note("nothing under the app's data root holds plaintext of nio's picture, thumbnail or file")

    # nio -> Mac: Save to File… on each received attachment writes the decrypted original where the save asks
    # (the suite's chooser folder stands in for the save panel).
    chooser = Path(t.choose_files()["FABRIC_SUITE_CHOOSE"])
    for path, words in ((peer_file, ("File:", peer_file.name)), (peer_picture, ("Photo",))):
        cell = (message_cells(app, sender, *words) or [{}])[0]
        try:
            how = press_named_action(t, app, "Save to File…", f"the Save to File… action of “{cell.get('description')}”",
                                     30, within=cell.get("path"))
            saved = t.wait(f"the saved “{path.name}” in {chooser}",
                           lambda: files_holding(chooser, {"original": sha(path.read_bytes())})["original"], 90)
            t.note(f"nio -> Mac: {how}: the app saved {Path(saved[0]).name}, the original bytes nio sent (sha256 equal)")
        except Fail as failure:
            others = sorted(p.name for p in chooser.iterdir()) if chooser.exists() else []
            problems.append(f"nio -> Mac: Save to File… on “{cell.get('description')}”: {failure} (the folder holds "
                            f"{others})")

    # Mac -> nio, first a short text: the control for the file below (the room key reaching nio at all).
    control = f"before the file {secrets.token_hex(4)}"
    app.set("role=AXTextArea;label=Message", control)
    app.press("role=AXButton;exact=Send")
    try:
        got = nio.wait_message(t, room, lambda m: m.get("body") == control and m.get("decrypted"),
                               "bob's nio to decrypt the Mac's short text", 90)
        t.note(f"Mac -> nio: nio decrypted the Mac's short text {got.get('event_id')}")
    except Fail as failure:
        problems.append(f"Mac -> nio: the Mac's short text: {failure}; {after_send_as_file(t, app, nio, bob, alice, room)}")

    # Mac -> nio: a text too long for one event, which the server refuses; the row's Send as File sends it as a file.
    app.set("role=AXTextArea;label=Message", long_text)
    app.press("role=AXButton;exact=Send")
    how = press_named_action(t, app, "Send as File", "the refused message's Send as File", 90)
    t.note(f"the {len(long_text)} character text was refused as too long; {how}")
    sent_keys = [check_sent(t, app, nio, bob, alice, room, "m.file", MediaSends_pasted, long_text.encode(), problems)]

    # Mac -> nio: a picture and a file the composer takes from Add › Photos… and Add › Files…, answered by the
    # suite's chooser (FABRIC_SUITE_CHOOSE) instead of a panel.
    for path, item, msgtype in ((my_picture, "Photos…", "m.image"), (my_file, "Files…", "m.file")):
        t.choose_files(path)
        try:
            attach(t, app, item, path.name)
            app.press("role=AXButton;exact=Send")
        except Fail as failure:
            problems.append(f"Mac -> nio: Add › {item} with “{path.name}” chosen: {failure}")
            continue
        sent_keys.append(check_sent(t, app, nio, bob, alice, room, msgtype, path.name, path.read_bytes(), problems))
    sent_keys = [k for k in sent_keys if k]

    entries = t.log(f"processID == {app.pid}")
    secrets_seen = [alice.password, long_text[:40], peer_file.read_text()[:40],
                    uploads[peer_file]["key"]["k"], my_file.read_text()[:40], *sent_keys]
    leaks = [f"[{e.get('category')}] {e.get('eventMessage', '')[:160]}" for e in entries
             if any(w and w in e.get("eventMessage", "") for w in secrets_seen)]
    if leaks:
        problems.append(f"the app's unified log holds file contents, an attachment key or alice's password: {leaks[:3]}")
    else:
        t.note(f"none of the app's {len(entries)} unified log entries since launch holds alice's password, the files' "
               f"contents or an attachment key")
    t.check(not problems, "; ".join(problems))
