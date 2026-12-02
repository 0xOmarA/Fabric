"""C2. Inline images, thumbnails, Quick Look, download, authenticated media. Since image-viewer (544cb646b) a picture
opens in Fabric's own viewer inside the window and only a document opens Quick Look; the row checks both.

The app signs in through a counting proxy in front of the row's tuwunel, so every request it makes is recorded with its
path, its answer and the token it carried (kept in memory, never printed). Bob uploads straight to tuwunel, so the
proxy sees the app's traffic only.
"""

from __future__ import annotations

import hashlib
import http.client
import io
import json
import math
import os
import random
import re
import secrets
import shutil
import struct
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import wave
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import App, Fail, Row, act_on_message, row

HOP_BY_HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailers",
              "transfer-encoding", "upgrade", "host", "content-length"}
FFMPEG = Path("/opt/homebrew/bin/ffmpeg")
AFCONVERT = Path("/usr/bin/afconvert")


# MARK: The counting proxy


class Seen:
    """One request the proxy forwarded."""

    def __init__(self, method: str, path: str, token: Optional[str], via: str, status: int, size: int, at: float):
        self.method = method
        self.path = path
        self.token = token
        self.via = via
        self.status = status
        self.size = size
        self.at = at

    def shown(self) -> str:
        auth = {"header": "token in the Authorization header", "query": "token in the query",
                "none": "no token"}[self.via]
        return f"{self.method} {self.path} -> {self.status}, {self.size} bytes, {auth}"


class CountingProxy:
    """A threaded HTTP proxy on 127.0.0.1:`port` that forwards everything to `upstream` and records each request."""

    def __init__(self, upstream_port: int, port: int):
        self.upstream_port = upstream_port
        self.url = f"http://127.0.0.1:{port}"
        self.seen: List[Seen] = []
        self.lock = threading.Lock()
        # Paths (substrings) the proxy answers 503 without asking the server, while they are listed (C2V's failure).
        self.refusing: List[str] = []
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:  # quiet: never print paths or tokens
                pass

            def forward(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else None
                parsed = urllib.parse.urlsplit(self.path)
                query = urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
                header = self.headers.get("Authorization", "")
                token, via = None, "none"
                if header.lower().startswith("bearer "):
                    token, via = header[7:].strip(), "header"
                elif any(k == "access_token" for k, _ in query):
                    token, via = next(v for k, v in query if k == "access_token"), "query"
                shown_query = urllib.parse.urlencode([(k, "<redacted>" if k == "access_token" else v) for k, v in query])
                shown = parsed.path + (f"?{shown_query}" if shown_query else "")
                headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP_BY_HOP}
                with proxy.lock:
                    refused = any(needle in parsed.path for needle in proxy.refusing)
                upstream = http.client.HTTPConnection("127.0.0.1", proxy.upstream_port, timeout=120)
                try:
                    if refused:
                        raise ConnectionRefusedError("refused by the row")
                    upstream.request(self.command, self.path, body=body, headers=headers)
                    answer = upstream.getresponse()
                    data = answer.read()
                    status = answer.status
                    reply_headers = [(k, v) for k, v in answer.getheaders() if k.lower() not in HOP_BY_HOP]
                except OSError:
                    status, data, reply_headers = (503 if refused else 502), b"", []
                finally:
                    upstream.close()
                with proxy.lock:
                    proxy.seen.append(Seen(self.command, shown, token, via, status, len(data), time.monotonic()))
                try:
                    self.send_response(status)
                    for key, value in reply_headers:
                        self.send_header(key, value)
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    if self.command != "HEAD":
                        self.wfile.write(data)
                except OSError:
                    pass

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = do_HEAD = forward  # noqa: E731

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:  # a client that hung up: nothing to do
                pass

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def requests(self, needle: str = "", since: float = 0.0) -> List[Seen]:
        with self.lock:
            return [s for s in self.seen if needle in s.path and s.at >= since]

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


# MARK: Media the other user sends


def png(width: int, height: int) -> bytes:
    """An RGB PNG of `width` x `height`: a gradient with noise in the low bits, so it does not compress to nothing."""
    rng = random.Random(width * 7919 + height)
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            rows += bytes(((x * 255 // width) ^ rng.getrandbits(4), (y * 255 // height) ^ rng.getrandbits(4),
                           ((x + y) * 255 // (width + height)) ^ rng.getrandbits(4)))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes(rows), 6)) + chunk(b"IEND", b"")


def audio_m4a(folder: Path) -> bytes:
    """One second of a quiet tone as AAC in an M4A, converted by afconvert (nothing is played)."""
    wav = folder / "tone.wav"
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(22050)
        out.writeframes(b"".join(struct.pack("<h", int(2000 * math.sin(2 * math.pi * 440 * i / 22050)))
                                 for i in range(22050)))
    wav.write_bytes(buffer.getvalue())
    m4a = folder / "tone.m4a"
    subprocess.run([str(AFCONVERT), "-f", "m4af", "-d", "aac", str(wav), str(m4a)], check=True, capture_output=True,
                   timeout=60, stdin=subprocess.DEVNULL)
    return m4a.read_bytes()


def video_mp4(folder: Path, seconds: int = 1) -> Optional[bytes]:
    """One silent second of a test pattern as H.264 MP4, when ffmpeg is installed; None otherwise."""
    if not FFMPEG.exists():
        return None
    mp4 = folder / "clip.mp4"
    subprocess.run([str(FFMPEG), "-v", "error", "-f", "lavfi", "-i", f"testsrc=duration={seconds}:size=320x240:rate=10", "-an",
                    "-pix_fmt", "yuv420p", "-y", str(mp4)], check=True, capture_output=True, timeout=120,
                   stdin=subprocess.DEVNULL)
    return mp4.read_bytes()


def upload(user: matrix.User, data: bytes, content_type: str, filename: str) -> str:
    """Uploads `data` as `user` straight to the server; returns the mxc URI."""
    req = urllib.request.Request(f"{user.base}/_matrix/media/v3/upload?filename={matrix.quote(filename)}", data=data,
                                 method="POST")
    req.add_header("Content-Type", content_type)
    req.add_header("Authorization", "Bearer " + user.token)
    try:
        with urllib.request.urlopen(req, timeout=120) as response:
            return json.loads(response.read())["content_uri"]
    except urllib.error.HTTPError as error:
        raise matrix.MatrixError("POST", "/_matrix/media/v3/upload", error.code, error.read().decode(errors="replace"))


def send_media(user: matrix.User, room: str, msgtype: str, name: str, mxc: str, info: Dict[str, Any]) -> str:
    content = {"msgtype": msgtype, "body": name, "filename": name, "url": mxc, "info": info}
    return user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{uuid.uuid4().hex}",
                     content)["event_id"]


class Sent:
    def __init__(self, kind: str, name: str, data: bytes, mxc: str, label: str):
        self.kind = kind
        self.name = name
        self.data = data
        self.mxc = mxc
        self.media_id = mxc.rsplit("/", 1)[-1]
        self.digest = hashlib.sha256(data).hexdigest()
        self.label = label


# MARK: What the window and the data root show


def plain(words: str) -> str:
    """`words` without the bidi isolates the app puts around names (U+2068, U+2069)."""
    return words.replace("\u2068", "").replace("\u2069", "")


# A picture row's label (TimelineRowDescription, then TimelineRowView.accessibilityLabel) is "<sender>, <time>, <kind>"
# and then, each only when it applies: the shield in a word or two ("no verification"; its sentence is the row's help,
# not its label), "edited", who reacted, the thread's replies, and last, while the picture is not drawn,
# its state: "loading", "not loaded, <size>" with Load (images-load-or-say-why), or the failure's sentence the tile shows.
# A drawn picture is listed as the row's AXImage child. So a row is found by its text up to the kind and its state is
# read from its child or from its last words, never from what the label ends with. The words are the app's English
# strings, read from the catalogue so the runner follows a change of wording.
STRINGS = Path(__file__).resolve().parents[2] / "Localization" / "en.strings"


def app_strings(path: Path = STRINGS) -> Dict[str, str]:
    """The app's English strings by key (`"key" = "value";` lines of `Localization/en.strings`)."""
    found = {}
    for key, value in re.findall(r'^"([^"]+)"\s*=\s*"((?:[^"\\]|\\.)*)";', path.read_text(encoding="utf-8"), re.M):
        found[key] = value.replace('\\"', '"').replace("\\n", "\n").replace("\\\\", "\\")
    return found


_WORDS = app_strings()
LOADING = ", " + _WORDS["a11yPictureLoading"]
NOT_LOADED = ", " + _WORDS["a11yPictureNotLoaded"].split("%1$@")[0]
NOT_LOADED_SIZE = re.compile(r"[0-9][0-9.,]*\s?(bytes|[KMGT]B)")
FAILURES = tuple(value for key, value in sorted(_WORDS.items()) if key.startswith("mediaTileFailed"))

# The states `media_state` names.
DRAWN = "drawn"            # the row lists its drawn picture as an AXImage child
SHOWN = "shown"            # no state words after the kind: drawn, or a kind that draws no picture (file, video, audio)
LOADING_STATE = "loading"  # "…, loading": the placeholder, the picture asked for
NOT_LOADED_STATE = "not loaded"  # "…, not loaded, 2 MB" with Load: over the automatic limit, waiting to be asked
FAILED = "failed"          # "…, <the tile's failure sentence>"


def media_rest(words: str, sender: str, label: str) -> Optional[str]:
    """What follows "<sender…>, <time>, <label>" in a row read as `words` ("" when nothing does); None when the row is
    not `sender`'s (its name starts with `sender`; tuwunel adds a suffix) or its kind is not `label`."""
    if not words.startswith(sender):
        return None
    found = re.match(r"[^,]*, [^,]+, " + re.escape(label) + r"(, .*)?$", words[len(sender):], re.S)
    return (found.group(1) or "") if found else None


def media_state(words: str, label: str, drawn: bool = False, sender: str = "") -> Optional[str]:
    """How a row read as `words` shows its media `label`, by name: DRAWN when `drawn` (the row has an AXImage child),
    LOADING, NOT_LOADED_STATE, FAILED, else SHOWN; None when `label` is not the row's kind after its sender and time."""
    rest = media_rest(words, sender, label)
    if rest is None:
        return None
    if drawn:
        return DRAWN
    if rest.endswith(LOADING):
        return LOADING_STATE
    _, marker, size = rest.rpartition(NOT_LOADED)
    if marker and NOT_LOADED_SIZE.fullmatch(size):
        return NOT_LOADED_STATE
    if any(rest.endswith(", " + sentence) for sentence in FAILURES):
        return FAILED
    return SHOWN


def media_failure(words: str) -> Optional[str]:
    """The failure's sentence a row read as `words` ends with, if any."""
    return next((sentence for sentence in FAILURES if words.endswith(", " + sentence)), None)


def media_rows(app: App, sender: str, label: str) -> List[Dict[str, Any]]:
    """The timeline rows from `sender` (its display name starts with it) whose kind is `label` ("Photo", "Video",
    "File: notes.txt"), in tree order, each a copy of its node with its state by name in "media_state" (`media_state`)
    and, for FAILED, the sentence in "media_failure"."""
    tree = app.tree()
    found = []
    for node in tree:
        if node["role"] != "AXCell":
            continue
        words = plain(node.get("description") or "")
        if media_rest(words, sender, label) is None:
            continue
        inside = node["path"] + "/"
        drawn = any(n["role"] == "AXImage" and n["path"].startswith(inside) and visible(n) for n in tree)
        state = media_state(words, label, drawn, sender)
        found.append(dict(node, media_state=state, media_failure=media_failure(words) if state == FAILED else None))
    return found


def visible(node: Dict[str, Any]) -> bool:
    """Whether `node` has a size on screen."""
    box = node.get("frame") or []
    return len(box) == 4 and box[2] > 0 and box[3] > 0


def picture_row(tree: List[Dict[str, Any]], name: str) -> Optional[Dict[str, Any]]:
    """The message cell whose drawn picture is the image named `name`. AppKit's own table cell is an empty AXCell too,
    and the message's cell (its label and actions) lies inside it, so the innermost cell holding the image is the row."""
    images = [n["path"] for n in tree if n["role"] == "AXImage" and plain(n.get("description") or "") == name]
    cells = [n for n in tree if n["role"] == "AXCell" and any(path.startswith(n["path"] + "/") for path in images)]
    return max(cells, key=lambda n: n["path"].count("/"), default=None)


def stops(tree: List[Dict[str, Any]], path: str) -> List[str]:
    """The elements from the nearest table or list down to the element at `path`, each as role, label, how many
    actions and children: whether a message is one stop or sits under an empty one."""
    by_path = {n["path"]: n for n in tree}
    chain = [n for p, n in by_path.items() if path == p or path.startswith(p + "/")]
    chain.sort(key=lambda n: n["path"].count("/"))
    top = max((i for i, n in enumerate(chain) if n["role"] in ("AXTable", "AXOutline", "AXList")), default=0)
    shown = []
    for node in chain[top:]:
        children = sum(1 for p in by_path if p.startswith(node["path"] + "/") and p.count("/") == node["path"].count("/") + 1)
        label = plain(node.get("description") or node.get("title") or "")
        shown.append(f"{node['role']} “{label[:40]}” ({len(custom_actions(node))} actions, {children} children)")
    return shown


# A sticker's kind as its row speaks it (TimelineText.summary, "previewSticker").
STICKER = _WORDS["previewSticker"]


def custom_actions(node: Dict[str, Any]) -> List[str]:
    """The names of an element's custom actions (AppKit lists them as "Name:<name>\\nTarget:...")."""
    names = []
    for action in node.get("actions", []):
        if action.startswith("Name:"):
            names.append(action[5:].split("\n", 1)[0])
    return names


def files_with_digest(root: Path, digest: str, size: int) -> List[Path]:
    """Files under `root` whose bytes hash to `digest`."""
    hits = []
    for folder, _, names in os.walk(root):
        for name in names:
            path = Path(folder) / name
            try:
                if path.stat().st_size != size:
                    continue
                if hashlib.sha256(path.read_bytes()).hexdigest() == digest:
                    hits.append(path)
            except OSError:
                continue
    return hits


VIEWER = ", image viewer"


def viewer_parts(app: App, name: str) -> Optional[Dict[str, Any]]:
    """Fabric's picture viewer over the window as an outside client reads it: the group named “<name>, image viewer”,
    the picture inside it (an AXImage whose name starts with the file name and that has a size) and its Close; None
    while there is no such group."""
    tree = app.tree()
    group = next((n for n in tree if n["role"] == "AXGroup" and plain(n.get("description") or "") == name + VIEWER), None)
    if group is None:
        return None
    inside = [n for n in tree if n["path"].startswith(group["path"] + "/")]
    picture = next((n for n in inside if n["role"] == "AXImage" and plain(n.get("description") or "").startswith(name)
                    and (n.get("frame") or [0, 0, 0, 0])[2] > 0 and (n.get("frame") or [0, 0, 0, 0])[3] > 0), None)
    close = next((n for n in inside if n["role"] == "AXButton"
                  and "Close" in (n.get("title"), n.get("description"))), None)
    return {"group": group, "picture": picture, "close": close}


def open_in_viewer(t: Row, app: App, findings: "Findings", opener: str, item: "Sent") -> None:
    """After `opener` on a picture's row: Fabric's viewer shows the picture inside the window, and its Close closes it
    (no Quick Look window is the picture's any more)."""
    try:
        shown = t.wait(f"Fabric's viewer “{item.name}{VIEWER}” showing the picture",
                       lambda: (lambda v: v if v and v["picture"] else None)(viewer_parts(app, item.name)), 30)
    except Fail as failure:
        groups = [plain(n.get("description") or "") for n in app.tree() if n["role"] == "AXGroup"
                  and VIEWER in (n.get("description") or "")]
        findings.check(False, f"{failure} (viewers: {groups or 'none'}; windows: {[n.get('title') for n in app.tree(0)]})")
        return
    picture = shown["picture"]
    quick_look = [n.get("title") for n in app.tree(0) if n["role"] == "AXWindow" and n.get("title") == item.name]
    findings.check(not quick_look, f"{opener} on the image row opened Fabric's viewer inside the window, showing the "
                                   f"picture “{plain(picture.get('description') or '')}” at {picture.get('frame')}; no "
                                   f"Quick Look window of it ({quick_look or 'none'})")
    if shown["close"] is None:
        findings.check(False, f"Fabric's viewer of “{item.name}” offers no Close to an outside client")
        return
    # Found again for the press: the viewer lays out as the picture arrives.
    close = (viewer_parts(app, item.name) or shown)["close"] or shown["close"]
    app.ax("press", f"path={close['path']};role=AXButton", check=False)
    try:
        t.wait(f"Fabric's viewer of “{item.name}” to close after its Close", lambda: viewer_parts(app, item.name) is None,
               20)
        findings.check(True, "the viewer's Close closed it")
    except Fail as failure:
        findings.check(False, str(failure))


class Findings:
    """Checks that go on after one fails, so one run shows every part of the row; `finish` fails with all of them."""

    def __init__(self, t: Row, name: str = "C2"):
        self.t = t
        self.name = name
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
            raise Fail(f"{len(self.failed)} part(s) of {self.name} not met: " + " | ".join(self.failed))


# MARK: The row


@row("C2", "Inline images, thumbnails, Quick Look, download, authenticated media", unlocked=True)
def c2(t: Row) -> None:
    server = t.server()
    proxy = CountingProxy(server.port, t.instance.port_base + 9)
    try:
        run_c2(t, server, proxy)
    finally:
        proxy.stop()


def run_c2(t: Row, server: Any, proxy: CountingProxy) -> None:
    findings = Findings(t)
    alice, bob = server.register("alice"), server.register("bob")
    choose = t.choose_files()
    chooser = Path(choose["FABRIC_SUITE_CHOOSE"])
    t.leak_scan = kit.LeakScan(t)
    app = t.launch(agent=False, extra_env=choose)

    class Through:
        url = proxy.url

    device = steps.sign_in(t, app, Through(), alice)
    steps.open_room(t, app, alice, bob, f"Media room {secrets.token_hex(2)}")

    # Bob sends a file, a video and audio, then the image last, so the image row is the newest and on screen.
    scratch = t.folder / "media"
    scratch.mkdir(exist_ok=True)
    tag = secrets.token_hex(3)
    sent: Dict[str, Sent] = {}
    notes = f"C2 notes {tag}\n".encode() + secrets.token_bytes(12000).hex().encode()
    name = f"c2-notes-{tag}.txt"
    mxc = upload(bob, notes, "text/plain", name)
    send_media(bob, t.room, "m.file", name, mxc, {"mimetype": "text/plain", "size": len(notes)})
    sent["file"] = Sent("file", name, notes, mxc, f"File: {name}")
    clip = video_mp4(scratch)
    if clip is None:
        t.note("ffmpeg is not installed here: the video is a few bytes labelled video/mp4, never decoded by this row")
        clip = b"\x00\x00\x00\x18ftypmp42" + secrets.token_bytes(2000)
    name = f"c2-clip-{tag}.mp4"
    mxc = upload(bob, clip, "video/mp4", name)
    send_media(bob, t.room, "m.video", name, mxc,
               {"mimetype": "video/mp4", "size": len(clip), "w": 320, "h": 240, "duration": 1000})
    sent["video"] = Sent("video", name, clip, mxc, "Video")
    tone = audio_m4a(scratch)
    name = f"c2-tone-{tag}.m4a"
    mxc = upload(bob, tone, "audio/mp4", name)
    send_media(bob, t.room, "m.audio", name, mxc, {"mimetype": "audio/mp4", "size": len(tone), "duration": 1000})
    sent["audio"] = Sent("audio", name, tone, mxc, "Audio message")
    picture = png(1600, 1200)
    name = f"c2-picture-{tag}.png"
    mxc = upload(bob, picture, "image/png", name)
    sent_at = time.monotonic()
    send_media(bob, t.room, "m.image", name, mxc,
               {"mimetype": "image/png", "size": len(picture), "w": 1600, "h": 1200})
    sent["image"] = Sent("image", name, picture, mxc, "Photo")
    image = sent["image"]
    t.note(f"bob uploaded straight to tuwunel and sent: a {len(notes)}-byte text file, a {len(clip)}-byte MP4, a "
           f"{len(tone)}-byte M4A and a 1600x1200 PNG of {len(picture)} bytes (sha256 {image.digest[:12]}…)")

    # Each message shows as a row of its kind.
    rows: Dict[str, Dict[str, Any]] = {}
    for kind in ("file", "video", "audio", "image"):
        item = sent[kind]
        try:
            rows[kind] = t.wait(f"bob's {kind} row (“{item.label}”) in the timeline",
                                lambda: (media_rows(app, bob.localpart, item.label) or [None])[0], 30)
            findings.check(True, f"the timeline shows bob's {kind} as a row read as “…, {item.label}”")
        except Fail as failure:
            timeline = [(n["role"], n.get("description") or n.get("title") or n.get("value")) for n in app.tree()
                        if any(w in (n.get("description") or n.get("title") or n.get("value") or "")
                               for w in (bob.localpart, item.label, item.name))]
            findings.check(False, f"{failure}; what the window shows that names bob, “{item.label}” or the file: "
                                  f"{timeline[:8] or 'nothing'}")

    # The inline image: a thumbnail of it is asked for, authenticated, and the original is not.
    thumbnail_path = f"/_matrix/client/v1/media/thumbnail/localhost/{image.media_id}"
    download_path = f"/_matrix/client/v1/media/download/localhost/{image.media_id}"
    thumbs: List[Seen] = []
    try:
        thumbs = t.wait("a thumbnail request for bob's image answered 200",
                        lambda: [s for s in proxy.requests(thumbnail_path) if s.status == 200], 45)
    except Fail as failure:
        findings.check(False, f"{failure}; the app asked for: "
                              f"{[s.shown() for s in proxy.requests('/media/')] or 'no media at all'}")
    if thumbs:
        first = thumbs[0]
        findings.check(first.size < len(picture),
                       f"the inline image came as a server thumbnail {first.at - sent_at:.1f} s after bob sent it: "
                       f"{first.shown()} (the original is {len(picture)} bytes)")
        if first.token:
            owner = matrix.request(server.url, "GET", "/_matrix/client/v3/account/whoami", first.token)
            findings.check(owner.get("user_id") == alice.user_id and owner.get("device_id") == device,
                           f"the thumbnail request's token is alice's, of the device the app signed in as "
                           f"({owner.get('user_id')}, device {owner.get('device_id')}; expected {device})")
        else:
            findings.check(False, "the thumbnail request carried no access token")
    # Drawn or placeholder: what Accessibility tells about the image row.
    # The row says "loading" until the thumbnail is decoded and drawn, then lists the picture as an image named by its
    # description (the event's body, here the file name); the read waits for the drawing, which follows the answer.
    image_row = rows.get("image")
    if image_row is not None:
        def drawn() -> Optional[Tuple[Dict[str, Any], Dict[str, Any]]]:
            tree = app.tree()
            row_now = next((n for n in tree if n["path"] == image_row["path"]), image_row)
            picture = next((n for n in tree if n["path"].startswith(image_row["path"] + "/") and n["role"] == "AXImage"),
                           None)
            return (row_now, picture) if picture else None
        try:
            row_now, picture = t.wait("the image row to list its drawn picture as an AXImage", drawn, 20)
            findings.check(picture.get("description") == image.name and "loading" not in row_now.get("description", ""),
                           f"the image row exposes the drawn picture to Accessibility: an AXImage “"
                           f"{picture.get('description')}” (expected “{image.name}”) at {picture.get('frame')}, and the "
                           f"row's label “{row_now.get('description')}” no longer says loading")
        except Fail as failure:
            exposed = [n for n in app.tree() if n["path"].startswith(image_row["path"] + "/")]
            findings.check(False, f"{failure}: the image row exposes the drawn picture to Accessibility (an AXImage "
                                  f"child), so a drawn image can be told from its placeholder; the row's children: "
                                  f"{[(n['role'], n.get('description')) for n in exposed] or 'none'}, its label “"
                                  f"{image_row.get('description')}”")

    # Checked after the reads above, which take seconds: an original fetched for the inline view would show by now.
    originals = proxy.requests(download_path)
    findings.check(not originals, "the inline view did not download the image's original "
                                  f"({len(originals)} requests to {download_path} before any open)")

    # Opening: a picture opens in Fabric's own viewer inside the window (image-viewer, 544cb646b), which an outside client
    # meets as a group named “<file name>, image viewer” holding the picture, an image named by the file name, and its
    # Close; a document still opens a Quick Look window titled with its name. Each fetches the original, authenticated.
    for kind in ("image", "file"):
        node = rows.get(kind)
        if node is None:
            continue
        names = custom_actions(node)
        t.note(f"the {kind} row's Accessibility actions: {names or 'none'}")
        opener = next((n for n in names if n.lower().startswith(("quick look", "open"))), None)
        if opener is None:
            findings.check(False, f"the {kind} row offers no Accessibility action that opens it (its actions: "
                                  f"{names or 'none'}; the app opens media on a double-click or Space only)")
            continue
        before = proxy.requests("/_matrix/client/v1/media/download/")
        item = sent[kind]
        # Found again just before acting: a viewer opened by the row before moves the window paths.
        def media_row() -> Optional[Dict[str, Any]]:
            return (media_rows(app, bob.localpart, item.label) or [None])[0]

        node = t.wait(f"bob's {kind} row in the timeline before {opener}", media_row, 30)
        opening = next(a for a in node["actions"] if a.startswith("Name:" + opener))
        act_on_message(app, f"{opener} on bob's {kind} row", media_row,
                       lambda query, found: app.ax("action", query, next(
                           (a for a in found["actions"] if a.startswith("Name:" + opener)), opening)),
                       last_seen=node["path"])
        if kind == "image":
            open_in_viewer(t, app, findings, opener, item)
        else:
            try:
                window = t.wait(f"a Quick Look window titled “{item.name}”",
                                lambda: next((n for n in app.tree(0) if n["role"] == "AXWindow"
                                              and n.get("title") == item.name), None), 30)
                findings.check(True, f"{opener} on the {kind} row (a document) opened a Quick Look window titled "
                                     f"“{window['title']}”")
            except Fail as failure:
                findings.check(False, f"{failure} (windows: {[n.get('title') for n in app.tree(0)]})")
        fetched = [s for s in proxy.requests(f"/_matrix/client/v1/media/download/localhost/{item.media_id}")
                   if s not in before and s.status == 200]
        findings.check(bool(fetched) and all(s.via == "header" for s in fetched),
                       f"opening the {kind} fetched its original, authenticated: "
                       f"{[s.shown() for s in fetched] or 'no download request'}")
        copies = files_with_digest(t.root, item.digest, len(item.data))
        findings.check(bool(copies), f"the {kind}'s original is on disk byte for byte under the data root "
                                     f"({[str(p.relative_to(t.root)) for p in copies] or 'no file with its sha256'})")

    # Download: Save to File… on the image and the file row. The test copy answers its save request with the row's
    # chooser folder (`t.choose_files`), so no panel shows; the saved bytes must be the ones bob sent.
    for kind in ("image", "file"):
        item = sent[kind]
        if rows.get(kind) is None:
            continue
        # Found again at the moment of the action, never a path read before the window changed.
        try:
            node = t.wait(f"bob's {kind} row in the timeline before Save to File…",
                          lambda: (media_rows(app, bob.localpart, item.label) or [None])[0], 30)
        except Fail as failure:
            findings.check(False, f"{failure}; the windows: {[n.get('title') for n in app.tree(0)]}")
            continue
        saver = next((a for a in node.get("actions", []) if a.startswith("Name:Save to File")), None)
        if saver is None:
            findings.check(False, f"the {kind} row offers Save to File… (its actions: {custom_actions(node) or 'none'})")
            continue
        before = proxy.requests(f"/_matrix/client/v1/media/download/localhost/{item.media_id}")
        act_on_message(app, f"Save to File… on bob's {kind} row",
                       lambda: (media_rows(app, bob.localpart, item.label) or [None])[0],
                       lambda query, found: app.ax("action", query, next(
                           (a for a in found.get("actions", []) if a.startswith("Name:Save to File")), saver)),
                       last_seen=node["path"])
        target = chooser / item.name
        try:
            t.wait(f"Save to File… on the {kind} row to write “{item.name}” into the chooser folder",
                   lambda: target.exists() and target.stat().st_size == len(item.data), 60)
            saved = hashlib.sha256(target.read_bytes()).hexdigest()
            findings.check(saved == item.digest,
                           f"Save to File… on the {kind} row wrote “{item.name}”, {target.stat().st_size} bytes, sha256 "
                           f"{saved[:12]}… (bob sent {len(item.data)} bytes, sha256 {item.digest[:12]}…)")
        except Fail as failure:
            others = sorted(p.name for p in chooser.iterdir()) if chooser.exists() else []
            findings.check(False, f"{failure} (the chooser folder holds {others or 'nothing'})")
        fetched = [s for s in proxy.requests(f"/_matrix/client/v1/media/download/localhost/{item.media_id}")
                   if s not in before]
        # Opening the row first fetched the original (checked above); a save may then write the copy that download
        # left, so it counts when every download of the original, before or now, was authenticated.
        earlier = [s for s in before if s.status == 200 and s.via == "header"]
        findings.check((any(s.status == 200 for s in fetched) or bool(earlier)) and all(s.via == "header" for s in fetched),
                       f"saving the {kind} wrote the original fetched authenticated: "
                       f"{[s.shown() for s in fetched] or 'no new request; the original came from ' + str([s.shown() for s in earlier])}")

    # Every media request authenticated, none to the old unauthenticated endpoints.
    media = proxy.requests("/media/")
    old = [s for s in media if s.path.startswith("/_matrix/media/")]
    findings.check(not old, f"no request went to the old /_matrix/media/ endpoints "
                            f"({[s.shown() for s in old] or 'none of the app’s requests'})")
    tokens = {s.token for s in media if s.token}
    unauthenticated = [s for s in media if s.via != "header"]
    findings.check(bool(media) and not unauthenticated,
                   f"all {len(media)} media requests the app made carried the access token in the Authorization "
                   f"header ({len(tokens)} distinct token(s); without: {[s.shown() for s in unauthenticated] or 'none'})")
    for token in tokens:
        owner = matrix.request(server.url, "GET", "/_matrix/client/v3/account/whoami", token)
        findings.check(owner.get("user_id") == alice.user_id,
                       f"a media request's token belongs to {owner.get('user_id')} (expected {alice.user_id})")
    t.note("media requests the proxy saw, in order: " + "; ".join(s.shown() for s in media))

    # The test's own secrets and message bodies stay out of the unified log.
    # One read of the app's entries, searched here, so no secret goes on a command line; a hit names where it was
    # logged, never the entry's text.
    entries = t.leak_scan.checked_entries([app.pid])
    secrets_and_bodies = [(token, "alice's access token") for token in tokens] + [
        (sent[k].name, f"the {k}'s file name (its message body)") for k in sent]
    leaks = []
    for secret, what in secrets_and_bodies:
        hits = [e for e in entries if secret in e.get("eventMessage", "")]
        if hits:
            leaks.append(f"{what}: {len(hits)} entries, first under {hits[0].get('subsystem')}/{hits[0].get('category')}")
    findings.check(not leaks, f"the app's unified log ({len(entries)} entries) holds neither the access token nor the "
                              f"media file names ({leaks or 'none found'})")
    findings.finish()


# MARK: C2V, the viewer's own behaviour


# Seconds a check that something does not happen (or does not change) keeps reading the window.
DWELL = 5
# tuwunel previews no loopback page by default; these let it preview the page this row serves on 127.0.0.1 (as C4).
PREVIEW_CONFIG = ('url_preview_domain_explicit_allowlist = ["127.0.0.1"]', "ip_range_denylist = []")


def link_page(title: str, image: str) -> bytes:
    """An HTML page with OpenGraph tags whose image is `image`."""
    return (f'<html><head><meta property="og:title" content="{title}"><meta property="og:description" content="A page C2V '
            f'serves on 127.0.0.1."><meta property="og:image" content="{image}"></head><body>x</body></html>').encode()


def viewer_named(app: App) -> Optional[str]:
    """The name of the picture Fabric's viewer shows now (its group “<name>, image viewer”), or None."""
    for node in app.tree():
        words = plain(node.get("description") or "")
        if node["role"] == "AXGroup" and words.endswith(VIEWER):
            return words[: -len(VIEWER)]
    return None


def viewer_button(app: App, label: str) -> Optional[Dict[str, Any]]:
    """The viewer's button named `label` (Previous Picture, Next Picture, Zoom In, Try Again, Close), or None while the
    viewer does not show it."""
    tree = app.tree()
    group = next((n for n in tree if n["role"] == "AXGroup" and plain(n.get("description") or "").endswith(VIEWER)), None)
    if group is None:
        return None
    return next((n for n in tree if n["path"].startswith(group["path"] + "/") and n["role"] == "AXButton"
                 and label in (n.get("title"), n.get("description"))), None)


def viewer_picture(app: App, name: str) -> Optional[Dict[str, Any]]:
    """The picture inside the viewer, named starting with `name`, once it has a size."""
    shown = viewer_parts(app, name)
    return shown["picture"] if shown else None


def press_viewer(app: App, label: str) -> bool:
    """Presses the viewer's button `label` when it shows; False when it does not."""
    button = viewer_button(app, label)
    if button is None:
        return False
    app.ax("press", f"path={button['path']};role=AXButton", check=False)
    return True


@row("C2V", "The media viewer pages, zooms and says why; a link's picture opens alone; a thread's picture opens", unlocked=True)
def c2v(t: Row) -> None:
    server = t.server(extra_config=PREVIEW_CONFIG)
    proxy = CountingProxy(server.port, t.instance.port_base + 9)
    site = t.folder / "site"
    site.mkdir()
    port = t.instance.port_base + 10
    pages = None
    try:
        tag = secrets.token_hex(3)
        title = f"Viewer page {tag}"
        (site / "card.png").write_bytes(png(800, 420))
        (site / "page.html").write_bytes(link_page(title, f"http://127.0.0.1:{port}/card.png"))
        log = open(t.folder / "pages.log", "w")
        pages = subprocess.Popen([sys.executable, "-m", "http.server", str(port), "--bind", "127.0.0.1", "--directory",
                                  str(site)], stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        run_c2v(t, server, proxy, f"http://127.0.0.1:{port}/page.html", title, tag)
    finally:
        proxy.stop()
        # The page server is this row's own child: it ends through the object that started it, never a computed pid.
        if pages is not None:
            pages.terminate()
            try:
                pages.wait(10)
            except subprocess.TimeoutExpired:
                pages.kill()
                pages.wait(5)


def run_c2v(t: Row, server: Any, proxy: CountingProxy, link: str, title: str, tag: str) -> None:
    findings = Findings(t, "C2V")
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)

    class Through:
        url = proxy.url

    steps.sign_in(t, app, Through(), alice)
    steps.open_room(t, app, alice, bob, f"Viewer room {tag}")

    # Bob sends four pictures in time order, the first larger than the space so it opens fitted; the last one's original
    # is refused by the proxy until the row lets it through. Then a sticker, a link with a picture, and a thread whose
    # reply is a picture.
    names = [f"c2v-{letter}-{tag}.png" for letter in "abcd"]
    sizes = [(1600, 1200), (640, 480), (640, 480), (640, 480)]
    pictures: List[Sent] = []
    for name, (width, height) in zip(names, sizes):
        data = png(width, height)
        mxc = upload(bob, data, "image/png", name)
        pictures.append(Sent("image", name, data, mxc, "Photo"))
    with proxy.lock:
        proxy.refusing.append(f"/media/download/localhost/{pictures[3].media_id}")
    for item, (width, height) in zip(pictures, sizes):
        send_media(bob, t.room, "m.image", item.name, item.mxc,
                   {"mimetype": "image/png", "size": len(item.data), "w": width, "h": height})
    sticker = png(160, 160)
    sticker_mxc = upload(bob, sticker, "image/png", f"wave-{tag}.png")
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(t.room)}/send/m.sticker/{uuid.uuid4().hex}",
             {"body": f"wave {tag}", "url": sticker_mxc, "info": {"mimetype": "image/png", "w": 160, "h": 160,
                                                                   "size": len(sticker)}})
    said = f"see {link} {tag}"
    bob.send_text(t.room, said)
    root_text = f"the map for {tag}"
    root = bob.send_text(t.room, root_text)
    thread_name = f"c2v-thread-{tag}.png"
    thread_data = png(640, 480)
    thread_mxc = upload(bob, thread_data, "image/png", thread_name)
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(t.room)}/send/m.room.message/{uuid.uuid4().hex}",
             {"msgtype": "m.image", "body": thread_name, "filename": thread_name, "url": thread_mxc,
              "info": {"mimetype": "image/png", "size": len(thread_data), "w": 640, "h": 480},
              "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True,
                               "m.in_reply_to": {"event_id": root}}})
    t.note(f"bob sent four pictures ({', '.join(names)}), a sticker, a link to {link} and a thread with the picture "
           f"{thread_name}; the proxy refuses {names[3]}'s original")

    # Paging: Open on the second picture; → reaches the third and then the refused fourth, which says why with Try Again;
    # Try Again, once the proxy lets the original through, shows it; ← three times reaches the first.
    def open_row(name: str) -> bool:
        try:
            # The conversation opens at its newest message and the pictures lie above it; a row not on screen lists no
            # drawn parts (row K6), so the wait scrolls the transcript up, as a VoiceOver user's reading does (row B40).
            def found_or_scrolled() -> Optional[Dict[str, Any]]:
                tree = app.tree()
                cell = picture_row(tree, name)
                if cell is not None:
                    return cell
                table = next((n for n in tree if n["role"] == "AXTable" and kit.name_of(n) == "Messages"), None)
                if table is not None:
                    holders = [n for n in tree if n["role"] == "AXScrollArea" and table["path"].startswith(n["path"] + "/")]
                    area = max(holders, key=lambda n: n["path"].count("/")) if holders else table
                    app.scroll(f"path={area['path']}", by=-300, times=2)
                return None
            cell = t.wait(f"the row of “{name}” with its picture drawn, scrolling up to it", found_or_scrolled, 45, interval=1.0)
        except Fail as failure:
            findings.check(False, str(failure))
            return False
        t.note(f"what an assistive application meets from the table to the row of “{name}”: "
               f"{' > '.join(stops(app.tree(), cell['path']))}")
        opener = next((a for a in cell.get("actions", []) if a.startswith("Name:Open")), None)
        if opener is None:
            findings.check(False, f"the row of “{name}” offers no Open action ({custom_actions(cell) or 'none'})")
            return False
        act_on_message(app, f"{opener} on the row of “{name}”", lambda: picture_row(app.tree(), name),
                       lambda query, found: app.ax("action", query, next(
                           (a for a in found.get("actions", []) if a.startswith("Name:Open")), opener)),
                       last_seen=cell["path"])
        return True

    if open_row(names[1]):
        shown = t.wait("the viewer showing the second picture", lambda: viewer_named(app) == names[1] or None, 30)
        findings.check(bool(shown) and viewer_button(app, "Previous Picture") is not None
                       and viewer_button(app, "Next Picture") is not None,
                       f"Open on “{names[1]}” showed it in the viewer with both arrows")
        press_viewer(app, "Next Picture")
        findings.check(bool(t.wait("the third picture", lambda: viewer_named(app) == names[2] or None, 20)),
                       "Next Picture moved to the next picture in time order")
        press_viewer(app, "Next Picture")
        try:
            t.wait("the refused picture's failure", lambda: viewer_button(app, "Try Again"), 45)
            texts = [plain(x) for x in app.texts()]
            findings.check(viewer_named(app) == names[3] and "Couldn’t load this picture" in texts
                           and viewer_button(app, "Next Picture") is None,
                           f"the refused original said why with Try Again, the newest picture with no Next arrow "
                           f"(the viewer's texts include: {[x for x in texts if 'load' in x.lower()][:3]})")
        except Fail as failure:
            findings.check(False, f"{failure}; the proxy answered {[s.shown() for s in proxy.requests(pictures[3].media_id)]}")
        with proxy.lock:
            proxy.refusing.clear()
        press_viewer(app, "Try Again")
        try:
            t.wait("the fourth picture's original after Try Again", lambda: viewer_picture(app, names[3]) and
                   viewer_button(app, "Try Again") is None, 60)
            findings.check(True, "Try Again, with the original let through, showed the picture")
        except Fail as failure:
            findings.check(False, f"{failure}; downloads since: {[s.shown() for s in proxy.requests(pictures[3].media_id)]}")
        for _ in range(3):
            press_viewer(app, "Previous Picture")
        findings.check(bool(t.wait("the first picture", lambda: viewer_named(app) == names[0] or None, 20))
                       and viewer_button(app, "Previous Picture") is None,
                       "Previous Picture three times reached the oldest picture, which has no Previous arrow")

        # Zoom: the 1600 x 1200 picture opens fitted; Zoom In steps until it stops at 800 percent and disables.
        picture = t.wait("the first picture drawn", lambda: viewer_picture(app, names[0]), 30)
        fitted = "fitted" in plain(picture.get("description") or "")
        for _ in range(16):
            zoom_in = viewer_button(app, "Zoom In")
            if zoom_in is None or not zoom_in.get("enabled", True):
                break
            press_viewer(app, "Zoom In")
        picture = viewer_picture(app, names[0]) or picture
        zoom_in = viewer_button(app, "Zoom In")
        findings.check(fitted and "800 percent" in plain(picture.get("description") or "")
                       and zoom_in is not None and not zoom_in.get("enabled", True),
                       f"the large picture opened fitted and Zoom In stopped at 800 percent, then disabled "
                       f"(picture “{plain(picture.get('description') or '')}”, Zoom In enabled "
                       f"{zoom_in.get('enabled') if zoom_in else 'absent'})")
        press_viewer(app, "Close")
        t.wait("the viewer closed", lambda: viewer_named(app) is None, 20)

    # A sticker opens nothing. Its row speaks its kind, "bob, 7:23 AM, Sticker", never its body (TimelineText).
    try:
        sticker_rows = t.wait("the sticker's row", lambda: media_rows(app, bob.localpart, STICKER) or None, 20)
    except Fail as failure:
        sticker_rows = []
        findings.check(False, f"{failure}: the sticker's row did not show (rows from bob: "
                              f"{[plain(n.get('description') or '') for n in app.tree() if n['role'] == 'AXCell' and plain(n.get('description') or '').startswith(bob.localpart)][-4:]})")
    if sticker_rows:
        opener = next((a for a in sticker_rows[0].get("actions", []) if a.startswith("Name:Open")), None)
        if opener:
            act_on_message(app, "Open on the sticker's row", lambda: (media_rows(app, bob.localpart, STICKER) or [None])[0],
                           lambda query, _: app.ax("action", query, opener), last_seen=sticker_rows[0]["path"])
        # Read for DWELL seconds, each half second, so a viewer the action would open had its time to show.
        later = []
        until = time.monotonic() + DWELL
        while time.monotonic() < until:
            later.append(viewer_named(app))
            time.sleep(0.5)
        findings.check(all(v is None for v in later),
                       f"the sticker opened no viewer in {len(later)} reads over {DWELL} s (its Open: {bool(opener)})")

    # A link's picture opens alone, named by the page's title, through the card's Open Picture; the card's press still
    # opens the link (recorded by the test copy, never followed).
    try:
        card = app.wait_for(f"the preview card “{title}”", 45, role="AXLink", label=title)
        opener = next((a for a in card.get("actions", []) if a.startswith("Name:Open Picture")), None)
        if opener is None:
            findings.check(False, f"the card offers no Open Picture ({custom_actions(card) or 'none'})")
        else:
            act_on_message(app, f"Open Picture on the preview card “{title}”",
                           lambda: app.find(role="AXLink", label=title),
                           lambda query, _: app.ax("action", query, opener), last_seen=card["path"])
            t.wait("the viewer showing the link's picture", lambda: viewer_named(app) == title or None, 45)
            findings.check(viewer_button(app, "Previous Picture") is None and viewer_button(app, "Next Picture") is None,
                           f"Open Picture showed the page's picture alone, named “{title}”, with no arrows")
            press_viewer(app, "Close")
            t.wait("the viewer closed", lambda: viewer_named(app) is None, 20)
        card = app.wait_for(f"the preview card “{title}”", 15, role="AXLink", label=title)
        act_on_message(app, f"the press on the preview card “{title}”", lambda: app.find(role="AXLink", label=title),
                       lambda query, _: app.ax("press", query, check=False), last_seen=card["path"])
        record = t.root / "opened-links.txt"
        t.wait("the link recorded as opened", lambda: record.exists() and link in record.read_text(), 15)
        findings.check(viewer_named(app) is None, "pressing the rest of the card opened the link, not the viewer")
    except Fail as failure:
        findings.check(False, str(failure))

    # A thread reply's picture opens in the viewer from the thread card and stays shown.
    def replies_bar() -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if n["role"] == "AXButton" and "1 reply" in plain(n.get("description") or "")),
                    None)

    bar = replies_bar()
    if bar is None:
        findings.check(False, "the thread root shows no replies bar")
    else:
        act_on_message(app, "the press on the thread root's replies bar", replies_bar,
                       lambda query, _: app.ax("press", query, check=False), last_seen=bar["path"])
        app.wait_for("the thread card", 15, role="AXButton", exact="Close Thread")
        if open_row(thread_name):
            findings.check(bool(t.wait("the thread's picture in the viewer", lambda: viewer_named(app) == thread_name or None,
                                       30)), "Open on the thread's picture showed it in the viewer")
            # Read for DWELL seconds: the room's first gallery page arrives meanwhile and must not move the viewer.
            kept = []
            until = time.monotonic() + DWELL
            while time.monotonic() < until:
                kept.append(viewer_named(app))
                time.sleep(0.5)
            findings.check(all(v == thread_name for v in kept),
                           f"the viewer stayed on the thread's picture for {DWELL} s ({len(kept)} reads)")
            press_viewer(app, "Close")
    findings.finish()
