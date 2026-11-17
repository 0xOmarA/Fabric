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
from kit import App, Fail, Row, row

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
                upstream = http.client.HTTPConnection("127.0.0.1", proxy.upstream_port, timeout=120)
                try:
                    upstream.request(self.command, self.path, body=body, headers=headers)
                    answer = upstream.getresponse()
                    data = answer.read()
                    status = answer.status
                    reply_headers = [(k, v) for k, v in answer.getheaders() if k.lower() not in HOP_BY_HOP]
                except OSError:
                    status, data, reply_headers = 502, b"", []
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


def video_mp4(folder: Path) -> Optional[bytes]:
    """One silent second of a test pattern as H.264 MP4, when ffmpeg is installed; None otherwise."""
    if not FFMPEG.exists():
        return None
    mp4 = folder / "clip.mp4"
    subprocess.run([str(FFMPEG), "-v", "error", "-f", "lavfi", "-i", "testsrc=duration=1:size=320x240:rate=10", "-an",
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


# What a picture row's label ends with while its picture is not drawn (TimelineRowView's accessibilityLabel): "loading",
# or, for a picture over the automatic download limit with no thumbnail, "not loaded, <size>" with a Load button
# (images-load-or-say-why, eea2a23aa).
LOADING = ", loading"
NOT_LOADED = ", not loaded, "
NOT_LOADED_SIZE = re.compile(r"[0-9][0-9.,]*\s?(bytes|[KMGT]B)")


def media_state(words: str, label: str) -> Optional[str]:
    """How a row read as `words` shows its media `label`: "shown" ("…, Photo"), "loading" ("…, Photo, loading"),
    "not loaded" ("…, Photo, not loaded, 2 MB"); None when the label is not the row's media summary."""
    if words.endswith(", " + label):
        return "shown"
    if words.endswith(", " + label + LOADING):
        return "loading"
    _, marker, size = words.rpartition(", " + label + NOT_LOADED)
    if marker and NOT_LOADED_SIZE.fullmatch(size):
        return "not loaded"
    return None


def media_rows(app: App, sender: str, label: str) -> List[Dict[str, Any]]:
    """The timeline rows from `sender` (its display name starts with it; tuwunel adds a suffix) whose label ends with
    `label`, the row's one-line media summary: "bob 💕, 3:25 AM, Photo", "…, Photo, loading" while a picture has not
    been drawn, or "…, Photo, not loaded, 2 MB" for a picture the app waits to be asked to load (`media_state`)."""
    found = []
    for node in app.tree():
        words = plain(node.get("description") or "")
        if node["role"] == "AXCell" and words.startswith(sender) and media_state(words, label):
            found.append(node)
    return found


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
            raise Fail(f"{len(self.failed)} part(s) of C2 not met: " + " | ".join(self.failed))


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
        node = t.wait(f"bob's {kind} row in the timeline before {opener}",
                      lambda: (media_rows(app, bob.localpart, item.label) or [None])[0], 30)
        app.ax("action", f"path={node['path']}", next(a for a in node["actions"] if a.startswith("Name:" + opener)))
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
        app.ax("action", f"path={node['path']}", saver)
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
