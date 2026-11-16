"""C1. Send an image, a file, a video and audio, with progress, cancel and retry.

The app talks to its server through a small proxy of the row's own (`UploadProxy`), which can slow what the app sends,
so a large upload runs long enough to watch its progress, to stop the server in the middle of it and to try to cancel
it, and which notes every upload request it carries. Everything is checked from outside the app: the server's events
and media (downloaded as the other user with the authenticated endpoint), the proxy's record of upload requests, and
what the window exposes through Accessibility.

Files are chosen through the suite bundle's file-panel stand-in (`PANEL_SETTING`), never through AppKit's open panel:
before each choice the row puts exactly the files to choose into the stand-in's folder, and the app answers the Add
menu's Photos… or Files… with the files in it. A bundle without the stand-in cannot have a file chosen without driving
the real open panel, which no row may do: the row then runs what needs no file (sign-in, the Add menu, a message sent
while the server is stopped) and stops before anything opens a panel.
"""

from __future__ import annotations

import hashlib
import json
import mmap
import os
import re
import secrets
import shutil
import socket
import struct
import subprocess
import threading
import time
import urllib.error
import urllib.request
import zlib
from datetime import datetime
from pathlib import Path
from types import SimpleNamespace
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import AXDRIVE, Fail, Row, Server, row

# The suite-only environment setting of the file-panel stand-in (`FilePanels.folder`, `AppLaunchOptions`): a folder
# whose files, sorted by name, answer an open request (a save request writes into it). When the bundle's code does not
# know the name, the row stops before any file choice.
PANEL_SETTING: Optional[str] = "FABRIC_SUITE_CHOOSE"
UPLOAD = re.compile(rb"(?:POST|PUT) (/_matrix/media/v\d+/upload[^ ]*) HTTP/1\.[01]")
REQUEST = re.compile(rb"(GET|POST|PUT|DELETE|OPTIONS|HEAD) (/[^ ]*) HTTP/1\.[01]\r\n")
LARGE = 8 * 1024 * 1024
SLOW = 512 * 1024


# MARK: The proxy between the app and its server


class Upload:
    """One upload request the proxy carried: its path, the bytes it forwarded after the request line, and how it
    ended (`answered` once the server's response came back on its connection, `cut` when the connection closed
    first)."""

    def __init__(self, path: str):
        self.path = path
        self.started = time.monotonic()
        self.forwarded = 0
        self.last_byte = self.started
        self.end: Optional[str] = None
        self.status: Optional[int] = None
        # When and how the app's side of the connection ended while this upload was its request: "closed" (FIN) or
        # "reset" (RST); None while the app keeps it open.
        self.app_end: Optional[Tuple[str, float]] = None

    def __repr__(self) -> str:
        app = f", the app's side {self.app_end[0]}" if self.app_end else ""
        return f"{self.path.split('?')[0]} {self.forwarded} bytes {self.end or 'open'}" + (
            f" {self.status}" if self.status else "") + app


class UploadProxy:
    """A TCP relay on `port` to the server on `upstream`, which forwards what the app sends at most `rate` bytes a
    second per connection (None: as fast as it comes) and records each upload request."""

    def __init__(self, port: int, upstream: int):
        self.port = port
        self.upstream = upstream
        self.url = f"http://127.0.0.1:{port}"
        self.rate: Optional[int] = None
        self.uploads: List[Upload] = []
        self.lock = threading.Lock()
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        # A small receive buffer (inherited by every accepted connection, so the window it advertises stays small):
        # the app cannot hand megabytes to the kernel ahead of what the proxy forwards, so its progress and a cancel
        # are judged by what reaches the server, not by what sits in a buffer.
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 64 * 1024)
        self.listener.bind(("127.0.0.1", port))
        self.listener.listen(64)
        self.running = True
        self.sockets: List[socket.socket] = []
        threading.Thread(target=self._accept, daemon=True).start()

    def _accept(self) -> None:
        while self.running:
            try:
                client, _ = self.listener.accept()
            except OSError:
                return
            try:
                server = socket.create_connection(("127.0.0.1", self.upstream), timeout=5)
                server.settimeout(None)
            except OSError:
                client.close()
                continue
            with self.lock:
                self.sockets += [client, server]
            current: List[Optional[Upload]] = [None]
            threading.Thread(target=self._up, args=(client, server, current), daemon=True).start()
            threading.Thread(target=self._down, args=(server, client, current), daemon=True).start()

    def _up(self, source: socket.socket, target: socket.socket, current: List[Optional[Upload]]) -> None:
        tail = b""
        try:
            while True:
                try:
                    chunk = source.recv(16 * 1024)
                except ConnectionResetError:
                    if current[0] is not None:
                        current[0].app_end = ("reset", time.monotonic())
                    raise
                if not chunk:
                    if current[0] is not None:
                        current[0].app_end = ("closed", time.monotonic())
                    break
                window = tail + chunk
                for match in REQUEST.finditer(window):
                    if match.start() < len(tail) and match.end() <= len(tail):
                        continue
                    upload = UPLOAD.match(window, match.start())
                    if upload:
                        entry = Upload(upload.group(1).decode(errors="replace"))
                        with self.lock:
                            self.uploads.append(entry)
                        current[0] = entry
                    else:
                        current[0] = None
                tail = window[-200:]
                rate = self.rate
                if rate:
                    time.sleep(len(chunk) / rate)
                target.sendall(chunk)
                entry = current[0]
                if entry is not None:
                    entry.forwarded += len(chunk)
                    entry.last_byte = time.monotonic()
        except OSError:
            pass
        finally:
            self._close(source, target, current)

    def _down(self, source: socket.socket, target: socket.socket, current: List[Optional[Upload]]) -> None:
        try:
            while True:
                chunk = source.recv(64 * 1024)
                if not chunk:
                    break
                entry = current[0]
                status = re.match(rb"HTTP/1\.[01] (\d{3})", chunk)
                if entry is not None and status and entry.end is None:
                    entry.end, entry.status = "answered", int(status.group(1))
                target.sendall(chunk)
        except OSError:
            pass
        finally:
            self._close(source, target, current)

    def _close(self, a: socket.socket, b: socket.socket, current: List[Optional[Upload]]) -> None:
        entry = current[0]
        if entry is not None and entry.end is None:
            entry.end = "cut"
        for s in (a, b):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            s.close()

    def named(self, name_bytes: int) -> List[Upload]:
        """The uploads whose forwarded bytes reached at least `name_bytes` (the large file's uploads)."""
        with self.lock:
            return [u for u in self.uploads if u.forwarded >= name_bytes]

    def since(self, index: int) -> List[Upload]:
        with self.lock:
            return list(self.uploads[index:])

    def count(self) -> int:
        with self.lock:
            return len(self.uploads)

    def stop(self) -> None:
        self.running = False
        self.listener.close()
        with self.lock:
            for s in self.sockets:
                try:
                    s.close()
                except OSError:
                    pass


# MARK: Files the row sends


def png(path: Path, width: int, height: int) -> None:
    """An 8-bit RGB PNG of noise (so it does not compress and a thumbnail is smaller than it)."""
    raw = bytearray()
    noise = secrets.token_bytes(width * 3 * height)
    for y in range(height):
        raw.append(0)
        raw += noise[y * width * 3:(y + 1) * width * 3]

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes(raw), 1))
                     + chunk(b"IEND", b""))


def png_pixels(data: bytes) -> Tuple[int, int, bytes]:
    """The RGB pixels of an 8-bit, non-interlaced RGB or RGBA PNG (what ImageIO writes for the row's image)."""
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise Fail("the downloaded image is not a PNG")
    offset, idat, header = 8, b"", None
    while offset < len(data):
        length, kind = struct.unpack(">I4s", data[offset:offset + 8])
        body = data[offset + 8:offset + 8 + length]
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat += body
        offset += 12 + length
    if header is None:
        raise Fail("the downloaded PNG has no header")
    width, height, depth, colour, _, _, interlace = header
    if depth != 8 or colour not in (2, 6) or interlace:
        raise Fail(f"the downloaded PNG is depth {depth}, colour type {colour}, interlace {interlace}; the row compares "
                   f"8-bit RGB or RGBA only")
    channels = 3 if colour == 2 else 4
    stride = width * channels
    raw = zlib.decompress(idat)
    out = bytearray()
    previous = bytearray(stride)
    for y in range(height):
        kind = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            left = line[i - channels] if i >= channels else 0
            up = previous[i]
            corner = previous[i - channels] if i >= channels else 0
            if kind == 1:
                line[i] = (line[i] + left) & 0xFF
            elif kind == 2:
                line[i] = (line[i] + up) & 0xFF
            elif kind == 3:
                line[i] = (line[i] + (left + up) // 2) & 0xFF
            elif kind == 4:
                p = left + up - corner
                pa, pb, pc = abs(p - left), abs(p - up), abs(p - corner)
                line[i] = (line[i] + (left if pa <= pb and pa <= pc else up if pb <= pc else corner)) & 0xFF
        previous = line
        if channels == 4:
            out += bytes(b for j, b in enumerate(line) if j % 4 != 3)
        else:
            out += line
    return width, height, bytes(out)


def make_files(folder: Path) -> Dict[str, Path]:
    """The row's four kinds and its large files, made on this Mac without playing anything: a noise PNG, a text file,
    an H.264 MP4 of 2 s (ffmpeg's test pattern through VideoToolbox), an AAC M4A of 3 s (afconvert of a sine WAV), and
    random files of `LARGE` bytes."""
    folder.mkdir(parents=True, exist_ok=True)
    files = {"image": folder / "photo.png", "file": folder / "notes.txt", "video": folder / "clip.mp4",
             "audio": folder / "tone.m4a"}
    png(files["image"], 1024, 768)
    files["file"].write_text("".join(f"line {i} {secrets.token_hex(16)}\n" for i in range(400)))
    ffmpeg = shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"
    if not Path(ffmpeg).exists():
        raise Fail("the row makes its video with ffmpeg, and there is none on this Mac")
    for codec in ("h264_videotoolbox", "mpeg4"):
        made = subprocess.run([ffmpeg, "-hide_banner", "-loglevel", "error", "-nostdin", "-f", "lavfi", "-i",
                               "testsrc=size=320x240:rate=25", "-t", "2", "-c:v", codec, "-pix_fmt", "yuv420p",
                               "-movflags", "+faststart", "-y", str(files["video"])], capture_output=True, timeout=120)
        if made.returncode == 0:
            break
    else:
        raise Fail(f"ffmpeg could not make the row's video: {made.stderr.decode()[-300:]}")
    wav = folder / "tone.wav"
    import math
    import wave
    with wave.open(str(wav), "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(44100)
        out.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(i * 2 * math.pi * 440 / 44100)))
                                 for i in range(44100 * 3)))
    subprocess.run(["/usr/bin/afconvert", "-f", "m4af", "-d", "aac", str(wav), str(files["audio"])], check=True,
                   capture_output=True, timeout=60)
    wav.unlink()
    for name in ("progress.bin", "retry.bin", "cancel.bin"):
        path = folder / name
        path.write_bytes(secrets.token_bytes(LARGE))
        files[name] = path
    return files


# MARK: The server's side


def download(server: Server, user: matrix.User, mxc: str) -> Tuple[bytes, str]:
    """The bytes and content type the server holds for `mxc`, through the authenticated download endpoint."""
    if not mxc.startswith("mxc://"):
        raise Fail(f"the event's url is not an mxc URI: {mxc!r}")
    origin, media = mxc[len("mxc://"):].split("/", 1)
    request = urllib.request.Request(f"{server.url}/_matrix/client/v1/media/download/{origin}/{media}")
    request.add_header("Authorization", "Bearer " + user.token)
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return response.read(), response.headers.get("Content-Type", "")
    except urllib.error.HTTPError as error:
        raise Fail(f"downloading {mxc} as {user.user_id}: HTTP {error.code}") from None


# What each server answers for the media address of an upload the app cut (`POST /upload` never finished): tuwunel
# knows no such media; Synapse created the address for an asynchronous upload and, once its wait for the bytes runs
# out, says they never came. Any refusal means the media is not served; a different answer is reported as a change in
# that server's behaviour, so it shows in the evidence.
CUT_MEDIA_ANSWER = {"tuwunel": (404, "M_NOT_FOUND"), "synapse": (504, "M_NOT_YET_UPLOADED")}


def media_answer(server: Server, user: matrix.User, mxc: str) -> Tuple[int, str, int]:
    """The server's answer to `user`'s authenticated download of `mxc`: HTTP status, errcode ("" for none) and the
    number of bytes served."""
    origin, media = mxc[len("mxc://"):].split("/", 1)
    request = urllib.request.Request(f"{server.url}/_matrix/client/v1/media/download/{origin}/{media}")
    request.add_header("Authorization", "Bearer " + user.token)
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return response.status, "", len(response.read())
    except urllib.error.HTTPError as error:
        try:
            errcode = json.loads(error.read() or b"{}").get("errcode", "")
        except ValueError:
            errcode = ""
        return error.code, errcode, 0


def media_events(user: matrix.User, room: str, sender: str) -> List[Dict[str, Any]]:
    """`sender`'s m.room.message events in `room`, oldest first."""
    found = [e for e in user.messages(room, 100) if e.get("type") == "m.room.message" and e.get("sender") == sender]
    return list(reversed(found))


def named(user: matrix.User, room: str, sender: str, body: str) -> List[Dict[str, Any]]:
    return [e for e in media_events(user, room, sender) if e.get("content", {}).get("body") == body]


# MARK: The matrix-nio peer (the host protocol of Tests/Peers/nio, as rows_c3.py drives it)

PEERS = kit.REPO / "Tests" / "Peers"
NIO_EXTENSIONS = [Path(__file__).resolve().parent / "nio_c1"]
NIO_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"
NIO_CLASSES = {"m.image": "RoomMessageImage", "m.file": "RoomMessageFile", "m.video": "RoomMessageVideo",
               "m.audio": "RoomMessageAudio"}


class NioPeer:
    """One matrix-nio device of `user` on its own peer host process, which stops with the row (it adds itself to
    the row's watches). Its sync is driven by the row; every request is bounded."""

    def __init__(self, t: Row, user: matrix.User):
        if not NIO_PYTHON.exists():
            raise kit.SetupError(f"the tools' Python environment is missing ({NIO_PYTHON}); link .tools first")
        self.log_path = t.folder / "nio-host.stderr.log"
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", TMPDIR=str(t.folder) + "/")
        self.process = subprocess.Popen([str(NIO_PYTHON), str(PEERS / "nio" / "peer_host.py")], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=open(self.log_path, "w"), text=True, env=env,
                                        cwd=str(t.folder), start_new_session=True)
        self.answers: Dict[int, Dict[str, Any]] = {}
        self.events: List[Dict[str, Any]] = []
        self.lock = threading.Condition()
        self.next_id = 0
        threading.Thread(target=self._read, daemon=True).start()
        t.watches.append(self)
        self.request({"peer": "p1", "cmd": "open_peer", "args": {"extensions": [str(e) for e in NIO_EXTENSIONS]}}, 60)
        self.device_id = self.call("login", homeserver=user.base, user_id=user.user_id, password=user.password,
                                   device_name="nio peer")["device_id"]
        self.sync()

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

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.request({"peer": "p1", "cmd": command, "args": args}, timeout)

    def sync(self) -> None:
        self.call("sync_once", timeout_ms=0)

    def message(self, t: Row, room: str, event_id: str) -> Dict[str, Any]:
        """The room message `event_id` as nio's sync delivered it (syncing while it waits)."""
        def found() -> Optional[Dict[str, Any]]:
            with self.lock:
                hit = next((e["data"] for e in self.events if e["event"] == "room_message"
                            and e["data"].get("room_id") == room and e["data"].get("event_id") == event_id), None)
            if hit is None:
                self.sync()
            return hit
        return t.wait(f"nio's sync to deliver {event_id}", found, 90, interval=0.5)

    def messages_named(self, room: str, body: str) -> List[Dict[str, Any]]:
        with self.lock:
            return [e["data"] for e in self.events if e["event"] == "room_message" and e["data"].get("room_id") == room
                    and e["data"].get("body") == body]

    def stop(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
                self.process.wait(5)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()


def nio_sees(t: Row, nio: NioPeer, room: str, event: Dict[str, Any], sha: str) -> str:
    """What the nio peer makes of `event`: delivered by its sync, parsed as the class of its msgtype, and its
    download through nio equal to `sha`. Returns the evidence; raises when nio disagrees."""
    content = event["content"]
    delivered = nio.message(t, room, event["event_id"])
    parsed = nio.call("ext_c1_parse", source=delivered["source"])
    wanted = NIO_CLASSES.get(content.get("msgtype", ""), "?")
    fetched = nio.call("ext_c1_download", timeout=120, mxc=content.get("url", ""))
    problems = []
    if parsed["class"] != wanted:
        problems.append(f"nio parses it as {parsed['class']}, not {wanted}")
    if fetched["sha256"] != sha:
        problems.append(f"nio downloads {fetched['length']} bytes whose SHA-256 differs from the server's copy")
    if problems:
        raise Fail(f"{content.get('body')}: " + "; ".join(problems))
    return f"nio: {parsed['class']}, downloads {fetched['length']} bytes of {fetched['content_type']} with the same SHA-256"


# MARK: The window's side


def hook_present(bundle: Path) -> bool:
    """Whether `PANEL_SETTING` is filled in and the bundle's code knows it (its name is in the executable or a
    framework)."""
    if not PANEL_SETTING:
        return False
    needle = PANEL_SETTING.encode()
    candidates = list((bundle / "Contents" / "MacOS").glob("*")) + list((bundle / "Contents" / "Frameworks").rglob("*"))
    for path in candidates:
        if not path.is_file() or path.is_symlink() or path.stat().st_size == 0:
            continue
        with open(path, "rb") as handle, mmap.mmap(handle.fileno(), 0, access=mmap.ACCESS_READ) as mapped:
            if mapped.find(needle) != -1:
                return True
    return False


def open_add_menu(t: Row, app: Any, item: Optional[str] = None) -> List[str]:
    """Presses the composer's Add button and returns the titles of the menu it opens; with `item`, presses that item
    while the menu is open. AppKit runs the menu inside the press, so the press runs in the background while the
    menu is read from the app's children; a test copy is never the active app, and its menu closes by itself within
    about two seconds, so the item is pressed as soon as it shows."""
    press = subprocess.Popen([str(AXDRIVE), "press", str(app.pid), "role=AXButton;exact=Add"],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
    try:
        def shown() -> List[str]:
            return [n["title"] for n in app.tree(4) if n["role"] == "AXMenuItem" and n.get("title")]
        titles = t.wait("the Add menu", shown, 20, interval=0.05)
        if item is not None:
            if item not in titles:
                raise Fail(f"the Add menu offers {', '.join(titles)}, not {item}")
            chosen = app.ax("press", f"role=AXMenuItem;exact={item}", check=False)
            if chosen.returncode != 0:
                raise Fail(f"pressing {item} in the Add menu: {chosen.stderr.strip()} (the menu closed first?)")
        else:
            app.ax("action", "role=AXMenu", "AXCancel", check=False)
        return titles
    finally:
        try:
            press.wait(30)
        except subprocess.TimeoutExpired:
            press.kill()


def chooser(t: Row, files: List[Path]) -> Dict[str, str]:
    """Makes `files` exactly what the next open request answers; returns the launch setting. The runner's
    `Row.choose_files` where it has it, else the same by hand (the folder `choose` of the row's folder)."""
    if hasattr(t, "choose_files"):
        return t.choose_files(*files)
    folder = t.folder / "choose"
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir()
    for source in files:
        shutil.copy2(source, folder / source.name)
    return {PANEL_SETTING or "": str(folder)}


def choose(t: Row, app: Any, item: str, files: List[Path]) -> None:
    """Makes `files` the next answer, picks `item` (Photos… or Files…) from the Add menu and waits for a chip of each
    file in the composer (a group described "<name>, <kind>, <size>"). The previous answer's files are gone from the
    folder by then, so the caller sends what it chose before choosing again."""
    chooser(t, files)
    open_add_menu(t, app, item)
    shown = t.wait(f"a chip of each of {', '.join(f.name for f in files)} in the composer after {item}",
                   lambda: (lambda c: c if all(any(d.startswith(f.name + ", ") for d in c) for f in files) else None)(
                       chips(app)), 30)
    t.note(f"{item} answered by the stand-in; the composer shows the chips {shown}")


def chips(app: Any) -> List[str]:
    """The composer's attachment chips by their descriptions ("notes.txt, Plain Text, 17 KB")."""
    return [n["description"] for n in app.tree() if n["role"] == "AXGroup"
            and re.match(r"^[^,]+\.[A-Za-z0-9]+, ", n.get("description", ""))]


ISOLATES = re.compile("[\u2066-\u2069]")


def plain(text: Optional[str]) -> str:
    """`text` without the invisible direction marks the app wraps names and numbers in (U+2066 to U+2069)."""
    return ISOLATES.sub("", text or "")


def pill(app: Any, name: str) -> Optional[Dict[str, Any]]:
    """The composer's upload pill while `name` uploads: a progress indicator labelled "Uploading <name>"."""
    return next((n for n in app.tree() if n["role"] == "AXProgressIndicator"
                 and f"Uploading {name}" in plain(n.get("description", "") + n.get("title", ""))), None)


def percent(node: Dict[str, Any]) -> Optional[int]:
    found = re.search(r"(\d+)\s*%", node.get("value", ""))
    return int(found.group(1)) if found else None


def send(app: Any) -> None:
    app.press("role=AXButton;exact=Send")


def failure_rows(app: Any) -> List[str]:
    """The timeline cells whose description says a message was not delivered or not sent (the failure line)."""
    return [n.get("description", "") for n in app.tree() if n["role"] in ("AXCell", "AXRow")
            and re.search(r"not delivered|not sent", plain(n.get("description")), re.I)]


def unreachable(app: Any) -> List[str]:
    """The window's notice that the server cannot be reached ("Can't reach localhost · Fabric will keep trying")."""
    return [x for x in app.texts() if re.search(r"can.t reach", x, re.I)]


def told(app: Any) -> List[str]:
    """What the window says about a send the stopped server did not take: the failure line or the notice."""
    return failure_rows(app) + unreachable(app)


def cell(app: Any, text: str) -> Optional[Dict[str, Any]]:
    """The timeline cell of the message whose description contains `text` (sender, time, then its text): the message's
    element, the one with custom actions ("Name:…"), whatever comes before them. A message with a menu lists
    AppKit's AXShowMenu first (since 2026-11-15, `TimelineMessageElement.menu`); the empty AppKit cell around the
    element has no actions."""
    return next((n for n in app.tree() if n["role"] == "AXCell" and text in plain(n.get("description"))
                 and any(a.startswith("Name:") for a in n.get("actions") or [])), None)


CANCEL_WORDS = re.compile(r"^(cancel( upload)?|stop( upload)?|delete( message)?|remove)$", re.I)


def cancel_controls(app: Any) -> List[Dict[str, Any]]:
    """Buttons and menu items the window shows that could cancel an upload, by their words."""
    return [n for n in app.tree() if n["role"] in ("AXButton", "AXMenuItem")
            and any(CANCEL_WORDS.match(n.get(k, "") or "") for k in ("title", "description"))]


def custom_actions(node: Dict[str, Any]) -> List[str]:
    """A cell's custom actions by title (the driver prints them as "Name:<title>\\nTarget:...")."""
    return [a.split("\n")[0][len("Name:"):] for a in node.get("actions", []) if a.startswith("Name:")]


# MARK: The row


@row("C1", "Send an image, a file, a video and audio, with progress, cancel and retry", unlocked=True)
def c1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    proxy = UploadProxy(t.instance.port_base + 5, server.port)
    try:
        run_c1(t, server, alice, bob, proxy)
    finally:
        proxy.stop()


def run_c1(t: Row, server: Server, alice: matrix.User, bob: matrix.User, proxy: UploadProxy) -> None:
    files = make_files(t.folder / "files")
    present = hook_present(t.bundle)
    app = t.launch(agent=False, extra_env=chooser(t, []) if present else {})
    steps.sign_in(t, app, SimpleNamespace(url=proxy.url), alice)
    room = steps.open_room(t, app, alice, bob, f"Media room {secrets.token_hex(2)}")
    nio = NioPeer(t, bob)
    t.note(f"a matrix-nio peer is signed in as {bob.user_id} (device {nio.device_id}) in the room")
    failures: List[str] = []

    def part(name: str, body: Callable[[], None]) -> None:
        try:
            body()
        except Fail as failure:
            failures.append(f"{name}: {failure}")
            t.note(f"PART FAILED, {name}: {failure}")

    if not present:
        part("the Add menu", lambda: add_menu(t, app))
        part("the stopped server and the resend", lambda: text_retry(t, app, server, alice, bob, room, proxy))
        raise Fail(f"{len(failures)} of the 2 parts that need no file failed: {' | '.join(failures) or 'none'}; and the "
                   f"suite bundle offers no way to choose a file but AppKit's open panel, which no row may drive "
                   f"(PANEL_SETTING is {PANEL_SETTING!r}, which the bundle's code does not know; paste reads the owner's "
                   f"clipboard and the window takes no drop), so the four kinds, progress, retry and cancel of an upload "
                   f"did not run. Needed: the file-panel stand-in (suite-seams); see "
                   f"{kit.REPO}/.build/acceptance-defects/c1.md")
    part("four kinds", lambda: kinds(t, app, server, alice, bob, room, nio, files))
    part("progress", lambda: progress(t, app, server, alice, bob, room, nio, files, proxy))
    part("retry", lambda: retry(t, app, server, alice, bob, room, nio, files, proxy))
    part("cancel", lambda: cancel(t, app, server, alice, bob, room, nio, files, proxy))
    part("the cancel after a relaunch with the agent", lambda: cancel_stays(t, app, alice, bob, room, nio, proxy))
    if failures:
        raise Fail(f"{len(failures)} of 5 parts failed: " + " | ".join(failures))


def add_menu(t: Row, app: Any) -> None:
    """The composer's Add button opens a menu of Photos… and Files…; the menu is dismissed without choosing, so no
    panel opens."""
    titles = open_add_menu(t, app)
    t.wait("the Add menu to close", lambda: not [n for n in app.tree(4) if n["role"] == "AXMenuItem"], 15)
    t.check("Photos…" in titles and "Files…" in titles,
            f"the composer's Add button opens a menu of {', '.join(titles)}; dismissed it without choosing")


def failure_shown(t: Row, app: Any, stopped: float) -> str:
    """With the server stopped (at `stopped`), waits for the window to say so: the message's failure line, or the
    notice that the server cannot be reached (Fabric keeps trying a server it cannot reach, by design); returns its
    words, how long it took and whether Try Again is offered."""
    said = t.wait("the window to say the server or the message did not get through", lambda: told(app), 240)
    again = app.find(role="AXButton", exact="Try Again")
    return (f"the window says “{said[0]}” {time.monotonic() - stopped:.1f} s after the server stopped"
            + (", with Try Again" if again else ", with no Try Again"))


# Seconds after a resent message landed during which no second copy may arrive.
RESEND_QUIET = 15


def try_again(t: Row, app: Any, sender: matrix.User, viewer: matrix.User, room: str, body: str) -> Dict[str, Any]:
    """With the server back, presses Try Again unless the message went by itself meanwhile; waits until the room
    holds it and the window has no failure line, and checks it is there exactly once."""
    landed = named(viewer, room, sender.user_id, body)
    if landed:
        t.note(f"“{body}” reached the room by itself once the server was back, before Try Again")
    elif app.find(role="AXButton", exact="Try Again"):
        app.press("role=AXButton;exact=Try Again")
        t.note("pressed Try Again")
    else:
        landed = [{"by itself": True}]
        t.note("the window offers no Try Again; waiting for the app's own resend")
    pressed = time.monotonic()
    event = t.wait(f"“{body}” on the server", lambda: named(viewer, room, sender.user_id, body), 180)[0]
    took = time.monotonic() - pressed
    t.wait("the window to drop its failure line and notice", lambda: not told(app), 90)
    # Counted after a quiet period, not the moment the first copy landed: Try Again pressed while the app's own resend
    # was under way would put a second copy in the room a moment later.
    quiet = time.monotonic()
    copies = named(viewer, room, sender.user_id, body)
    while time.monotonic() - quiet < RESEND_QUIET and len(copies) == 1:
        time.sleep(1)
        copies = named(viewer, room, sender.user_id, body)
    t.check(len(copies) == 1, f"“{body}” is in the room exactly once {RESEND_QUIET} s after it landed ({len(copies)} "
                              f"events, event {event['event_id']}), {took:.1f} s after "
                              + ("the server came back" if landed else "Try Again"))
    return event


def text_retry(t: Row, app: Any, server: Server, alice: matrix.User, bob: matrix.User, room: str,
               proxy: UploadProxy) -> None:
    """What the retry part relies on, checked on the real window with a text message sent while the server is
    stopped (no file needed): the window says the server cannot be reached or the message failed; once it is back
    (with Try Again where the window offers it) the message reaches the room exactly once."""
    body = f"sent while the server is stopped {secrets.token_hex(3)}"
    server.stop()
    stopped = time.monotonic()
    app.set("role=AXTextArea;label=Message", body)
    send(app)
    try:
        t.note(failure_shown(t, app, stopped))
    finally:
        if server.process is None or server.process.poll() is not None:
            server.start()
    try_again(t, app, alice, bob, room, body)


def kinds(t: Row, app: Any, server: Server, alice: matrix.User, bob: matrix.User, room: str, nio: NioPeer,
          files: Dict[str, Path]) -> None:
    """Photos… takes the image and the video and Files… the text file and the audio, each pair sent with one Send;
    each file is its own event with the right message type and details, and the server holds its bytes."""
    events: Dict[str, Dict[str, Any]] = {}
    for item, pair in (("Photos…", ("image", "video")), ("Files…", ("file", "audio"))):
        wanted = {files[kind].name for kind in pair}
        choose(t, app, item, [files[kind] for kind in pair])
        send(app)

        def arrived() -> Optional[Dict[str, Dict[str, Any]]]:
            found = {e["content"]["body"]: e for e in media_events(bob, room, alice.user_id)
                     if e.get("content", {}).get("body") in wanted}
            return found if len(found) == len(wanted) else None

        events.update(t.wait(f"the events of {', '.join(sorted(wanted))} from alice on the server", arrived, 180))
    for kind in ("image", "video", "file", "audio"):
        check_event(t, server, bob, nio, room, kind, files[kind], events[files[kind].name])
    copies = {files[k].name: len(named(bob, room, alice.user_id, files[k].name)) for k in ("image", "video", "file", "audio")}
    t.check(all(c == 1 for c in copies.values()), f"each of the four is in the room exactly once: {copies}")


EXPECTED = {
    "image": ("m.image", {"image/png"}),
    "file": ("m.file", {"text/plain"}),
    "video": ("m.video", {"video/mp4"}),
    "audio": ("m.audio", {"audio/mp4", "audio/x-m4a", "audio/m4a"}),
}


def check_event(t: Row, server: Server, viewer: matrix.User, nio: NioPeer, room: str, kind: str, source: Path,
                event: Dict[str, Any]) -> None:
    content = event["content"]
    info = content.get("info", {})
    msgtype, types = EXPECTED[kind]
    sent = source.read_bytes()
    problems = []
    if content.get("msgtype") != msgtype:
        problems.append(f"msgtype {content.get('msgtype')!r}, not {msgtype}")
    if info.get("mimetype") not in types:
        problems.append(f"info.mimetype {info.get('mimetype')!r}, not one of {sorted(types)}")
    data, served_type = download(server, viewer, content.get("url", ""))
    if served_type.split(";")[0].strip() != info.get("mimetype"):
        problems.append(f"the server serves it as {served_type!r}, the event says {info.get('mimetype')!r}")
    if info.get("size") != len(data):
        problems.append(f"info.size {info.get('size')} but the server holds {len(data)} bytes")
    if kind == "image":
        width, height, pixels = png_pixels(data)
        _, _, original = png_pixels(sent)
        same = "byte for byte" if data == sent else "pixel for pixel (the app rewrote the file)"
        if (width, height) != (1024, 768) or pixels != original:
            problems.append(f"the server's image is {width} x {height} and its pixels differ from what was sent")
        if (info.get("w"), info.get("h")) != (1024, 768):
            problems.append(f"info.w x info.h is {info.get('w')} x {info.get('h')}, not 1024 x 768")
    elif data != sent:
        problems.append(f"the server's {len(data)} bytes differ from the {len(sent)} bytes sent")
    else:
        same = "byte for byte"
    if kind == "video":
        if (info.get("w"), info.get("h")) != (320, 240):
            problems.append(f"info.w x info.h is {info.get('w')} x {info.get('h')}, not 320 x 240")
        if not isinstance(info.get("duration"), int) or abs(info["duration"] - 2000) > 150:
            problems.append(f"info.duration {info.get('duration')!r}, not about 2000 ms")
    if kind == "audio" and (not isinstance(info.get("duration"), int) or abs(info["duration"] - 3000) > 150):
        problems.append(f"info.duration {info.get('duration')!r}, not about 3000 ms")
    thumbnail = ""
    if kind in ("image", "video"):
        thumb, thumb_info = info.get("thumbnail_url"), info.get("thumbnail_info", {})
        if not thumb:
            problems.append("no info.thumbnail_url")
        else:
            thumb_data, thumb_type = download(server, viewer, thumb)
            if thumb_info.get("size") != len(thumb_data) or thumb_type.split(";")[0] != thumb_info.get("mimetype"):
                problems.append(f"the thumbnail is {len(thumb_data)} bytes of {thumb_type!r}, its info says "
                                f"{thumb_info.get('size')} of {thumb_info.get('mimetype')!r}")
            if not thumb_info.get("w") or not thumb_info.get("h"):
                problems.append(f"thumbnail_info has no size: {thumb_info}")
            thumbnail = (f", thumbnail {thumb_info.get('w')} x {thumb_info.get('h')} {thumb_info.get('mimetype')} "
                         f"{len(thumb_data)} bytes")
    if problems:
        raise Fail(f"{source.name} ({kind}), event {event['event_id']}: " + "; ".join(problems)
                   + f"; content {json.dumps(content, sort_keys=True)[:600]}")
    details = ", ".join(f"{k} {info[k]}" for k in ("w", "h", "duration") if k in info)
    seen = nio_sees(t, nio, room, event, hashlib.sha256(data).hexdigest())
    t.note(f"{source.name}: {msgtype}, {info['mimetype']}, {len(data)} bytes, the server's copy equals what was sent "
           f"{same}" + (f", {details}" if details else "") + thumbnail + f"; {seen}")


def progress(t: Row, app: Any, server: Server, alice: matrix.User, bob: matrix.User, room: str, nio: NioPeer,
             files: Dict[str, Path], proxy: UploadProxy) -> None:
    """A large file through the slowed proxy: the composer's pill names it and its percentage rises while it uploads;
    the server then holds it byte for byte."""
    source = files["progress.bin"]
    proxy.rate = SLOW
    try:
        choose(t, app, "Files…", [source])
        send(app)
        first = t.wait(f"the upload pill for {source.name}", lambda: pill(app, source.name), 60)
        seen = [percent(first)]
        deadline = time.monotonic() + LARGE / SLOW + 60
        while time.monotonic() < deadline:
            node = pill(app, source.name)
            if node is None:
                break
            value = percent(node)
            if value is not None and value != seen[-1]:
                seen.append(value)
            time.sleep(0.5)
        values = [v for v in seen if v is not None]
        t.check(len(values) >= 3 and values == sorted(values),
                f"the pill “Uploading {source.name}” showed the percentages {values} (rising, at least three)")
    finally:
        proxy.rate = None
    event = t.wait(f"{source.name} on the server", lambda: named(bob, room, alice.user_id, source.name), 120)[0]
    data, _ = download(server, bob, event["content"].get("url", ""))
    t.check(data == source.read_bytes() and event["content"].get("msgtype") == "m.file",
            f"{source.name}: m.file of {len(data)} bytes on the server, equal to what was sent")
    t.note(nio_sees(t, nio, room, event, hashlib.sha256(data).hexdigest()))


def retry(t: Row, app: Any, server: Server, alice: matrix.User, bob: matrix.User, room: str, nio: NioPeer,
          files: Dict[str, Path], proxy: UploadProxy) -> None:
    """The server stops while a large upload is in the middle (the proxy sees the upload cut); the window says so;
    with the server back the file arrives (by Try Again where the window offers it, else by the app's own resend)
    exactly once on the server and at nio, byte for byte."""
    source = files["retry.bin"]
    first_upload = proxy.count()
    proxy.rate = SLOW
    choose(t, app, "Files…", [source])
    send(app)
    cut_at = LARGE // 4
    t.wait(f"a quarter of {source.name} through the proxy",
           lambda: [u for u in proxy.since(first_upload) if u.forwarded >= cut_at], 120)
    proxy.rate = 16 * 1024  # the server takes seconds to stop; the upload must not finish meanwhile
    server.stop()
    stopped = time.monotonic()
    cut = t.wait(f"the proxy to see {source.name}'s upload cut by the stopped server",
                 lambda: [u for u in proxy.since(first_upload) if u.end == "cut"], 15)
    t.note(f"stopped the row's server with {source.name} partly uploaded; the proxy saw {cut[0]}")
    try:
        t.note(failure_shown(t, app, stopped))
    finally:
        proxy.rate = None
        server.start()
    event = try_again(t, app, alice, bob, room, source.name)
    t.wait("the proxy to carry no open upload", lambda: all(u.end for u in proxy.since(first_upload)), 60)
    data, _ = download(server, bob, event["content"].get("url", ""))
    t.note(nio_sees(t, nio, room, event, hashlib.sha256(source.read_bytes()).hexdigest()))
    nio.sync()
    t.check(len(nio.messages_named(room, source.name)) == 1, f"nio's sync delivered {source.name} exactly once")
    t.check(data == source.read_bytes(), f"{source.name} on the server equals what was sent; upload requests through "
                                         f"the proxy: {proxy.since(first_upload)}")


# Seconds the relaunched app and its agent are watched after a cancel: twice the longest pause the app takes between two
# tries of a request (60 s), so a queued send that survived the cancel has tried again at least once.
RESEND_WAIT = 120


def cancel_stays(t: Row, app: Any, alice: matrix.User, bob: matrix.User, room: str, nio: NioPeer,
                 proxy: UploadProxy) -> None:
    """The cancelled file stays cancelled across a Quit, the agent and the next launch: the window quits, the copy is
    launched again with its agent, the relaunched window proves it syncs (bob's new message in the room's transcript),
    and for RESEND_WAIT seconds neither the server, nio nor the proxy sees the file or a new upload."""
    cancelled = getattr(t, "cancelled", None)
    if cancelled is None:
        raise Fail("not run: the cancel part did not reach its check, so there is no cancelled file to follow")
    name, first_upload = cancelled
    after_cancel = proxy.count()
    app.quit()
    again = t.launch()
    t.wait("the background agent to run", t.agent_pid, 60)
    steps.wait_shows_anywhere(t, again, t.room_name, timeout=60)
    again.select(f"role=AXCell;label={t.room_name}")
    steps.wait_open(t, again, t.room_name, 30)
    alive = f"after the relaunch {secrets.token_hex(3)}"
    bob.send_text(room, alive)
    steps.wait_transcript_shows(t, again, t.room_name, alive, timeout=60)
    watched = time.monotonic()
    seen: List[str] = []
    while time.monotonic() - watched < RESEND_WAIT:
        if named(bob, room, alice.user_id, name):
            seen.append("an event of the file on the server")
        if proxy.since(after_cancel):
            seen.append(f"uploads through the proxy after the cancel: {proxy.since(after_cancel)}")
        if seen:
            break
        time.sleep(2)
    nio.sync()
    if nio.messages_named(room, name):
        seen.append("the file delivered to nio")
    t.check(not seen, f"the cancelled {name} stayed cancelled after Quit, the agent (pid {t.agent_pid()}) and a "
                      f"relaunch that synced (bob's “{alive}” in the transcript): for {RESEND_WAIT} s nothing of it "
                      f"reached the server, nio or the proxy" + (f"; but {'; '.join(seen)}" if seen else ""))


def app_closes(t: Row, app: Any, start: float, end: float) -> List[str]:
    """The app's (or its agent's) log lines "upload closed by its caller" stamped between `start` and `end` (wall
    seconds), each with its time: FabricNet writes one when the request's caller cancels it, so its stamp is the moment
    the app closed the upload."""
    pids = [str(app.pid)] + ([str(t.agent_pid())] if t.agent_pid() else [])
    who = " OR ".join(f"processIdentifier == {pid}" for pid in pids)
    found = []
    for entry in t.log(f'({who}) AND eventMessage CONTAINS "upload closed by its caller"'):
        stamp = entry.get("timestamp", "")
        try:
            when = datetime.strptime(stamp, "%Y-%m-%d %H:%M:%S.%f%z").timestamp()
        except ValueError:
            continue
        if start - 0.05 <= when <= end:
            found.append(f"{stamp[11:23]} {entry['eventMessage']}")
    return found


def cancel(t: Row, app: Any, server: Server, alice: matrix.User, bob: matrix.User, room: str, nio: NioPeer,
           files: Dict[str, Path], proxy: UploadProxy) -> None:
    """While a large upload runs, the window offers a way to cancel it; cancelling stops the upload and nothing of it
    reaches the room. Required by the owner's decision of 2026-11-13, over the design's C.6.1 (which said the upload row
    has no cancel); the control comes with branch spaces-media-gaps, so the part looks for it by its words: a button or
    menu item, or an action of the uploading message's cell, named Cancel, Cancel Upload, Stop or Delete.

    What passes (the lead's decision of 2026-11-13): the app closed the upload request within 1 s of the press, read from
    its own log ("upload closed by its caller", FabricNet); the proxy saw the body cut from the app's side; the server
    stored no upload, serves none of the cut upload's media and holds no event of the file; nio received nothing; the
    message left the window. The bytes the proxy still forwards after the press are noted as evidence, not judged: they
    are what macOS had accepted into the connection's send buffer before the close (URL loading closes a connection
    gracefully, so the system delivers them, then the FIN), and the server discards a body that never completes."""
    source = files["cancel.bin"]
    first_upload = proxy.count()
    proxy.rate = SLOW // 2
    try:
        choose(t, app, "Files…", [source])
        send(app)
        t.wait(f"the upload pill for {source.name}", lambda: pill(app, source.name), 60)
        t.wait(f"{source.name} flowing through the proxy",
               lambda: [u for u in proxy.since(first_upload) if u.forwarded >= 256 * 1024], 60)
        controls = cancel_controls(app)
        own = cell(app, source.name)
        actions = custom_actions(own) if own else []
        cancels = [a for a in actions if CANCEL_WORDS.match(a)]
        t.note(f"while {source.name} uploads, the window's cancel-like controls: "
               f"{[n.get('title') or n.get('description') for n in controls]}; its cell's actions: {actions}")
        if not controls and not cancels:
            raise Fail(f"nothing in the window cancels the running upload of {source.name} (no Cancel, Stop or Delete "
                       f"on its cell's actions ({actions or 'no cell found'}), the upload pill or the window)")
        before_press = time.time()
        if cancels:
            name = next(a for a in own["actions"] if a.startswith(f"Name:{cancels[0]}"))
            app.ax("action", f"path={own['path']}", name)
            pressed = time.monotonic()
            t.note(f"performed the cell's “{cancels[0]}”")
            controls = []
        if controls:
            control = controls[0]
            app.press(f"path={control['path']}")
            pressed = time.monotonic()
            t.note(f"pressed “{control.get('title') or control.get('description')}”")
        pressed_wall = time.time() - (time.monotonic() - pressed)
        t.wait(f"{source.name}'s upload pill to leave the window", lambda: pill(app, source.name) is None, 30)
        t.note(f"the upload pill went {time.monotonic() - pressed:.1f} s after the press")
        remaining = LARGE / (SLOW // 2) + 30
        deadline = time.monotonic() + remaining
        while time.monotonic() < deadline and not named(bob, room, alice.user_id, source.name):
            uploads = proxy.since(first_upload)
            if uploads and all(u.end for u in uploads) and time.monotonic() - max(u.last_byte for u in uploads) > 15:
                break
            time.sleep(1)
        uploads = proxy.since(first_upload)
        flowing = [u for u in uploads if u.last_byte > pressed + 2]
        drained = max((u.last_byte - pressed for u in uploads), default=0.0)
        t.note(f"evidence, not a condition: the proxy forwarded its last byte of {source.name} {drained:.1f} s after the "
               f"press ({len(flowing)} uploads still flowing more than 2 s after it): the bytes macOS had accepted "
               f"before the app closed the request")
        cut_by_app = [u for u in uploads if u.end == "cut" and u.app_end is not None]
        stored = [u for u in uploads if u.end == "answered" and u.status == 200]
        closes = app_closes(t, app, before_press, pressed_wall + 1.0)
        t.note(f"the app's log: {closes or 'no upload closed by its caller'} (press between "
               f"{time.strftime('%H:%M:%S', time.localtime(before_press))}.{int(before_press % 1 * 1000):03d} and "
               f"{pressed_wall - before_press:.3f} s later)")
        served = []
        for upload in uploads:
            found = re.match(r"/_matrix/media/v\d+/upload/([^/?]+)/([^/?]+)", upload.path)
            if found:
                mxc = f"mxc://{found.group(1)}/{found.group(2)}"
                status, errcode, size = media_answer(server, bob, mxc)
                if status == 200:
                    served.append(f"{mxc} ({size} bytes)")
                    continue
                kind = t.instance.homeserver
                said = f"HTTP {status} {errcode or '(no errcode)'}"
                known = CUT_MEDIA_ANSWER.get(kind)
                if known == (status, errcode):
                    t.note(f"{kind} serves none of the cut upload's media: {mxc} answers {said}, {kind}'s known answer "
                           f"for an address whose bytes never arrived")
                else:
                    t.note(f"CHANGED: {kind} serves none of the cut upload's media, but {mxc} answers {said} where it "
                           f"answered HTTP {known[0]} {known[1]} until now" if known else
                           f"{kind} serves none of the cut upload's media: {mxc} answers {said}")
        landed = named(bob, room, alice.user_id, source.name)
        nio.sync()
        seen = nio.messages_named(room, source.name)
        in_window = cell(app, source.name)
        for upload in stored:
            found = re.match(r"/_matrix/media/v\d+/upload/([^/?]+)/([^/?]+)", upload.path)
            if found:
                data, _ = download(server, bob, f"mxc://{found.group(1)}/{found.group(2)}")
                t.note(f"the server serves mxc://{found.group(1)}/{found.group(2)} after the cancel: {len(data)} bytes, "
                       f"{'equal to' if data == source.read_bytes() else 'not'} {source.name}")
        t.cancelled = (source.name, first_upload)
        t.check(bool(closes) and bool(uploads) and len(cut_by_app) == len(uploads) and not stored and not served
                and not landed and not seen and in_window is None,
                f"after the cancel: the app closed the request {'within 1 s of the press' if closes else 'not within 1 s'}, "
                f"{len(cut_by_app)} of {len(uploads)} uploads cut from the app's side at the proxy, {len(stored)} uploads "
                f"the server stored, {len(served)} of their media served ({served}), {len(landed)} events of "
                f"{source.name} in the room on the server, {len(seen)} delivered to nio, its message "
                f"{'still' if in_window else 'no longer'} in the window; uploads through the proxy: {uploads}")
    finally:
        proxy.rate = None
