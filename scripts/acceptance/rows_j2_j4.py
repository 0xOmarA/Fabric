"""J2-J4. What the logs hold: no secret and no message text, Export Logs' file, and the signposts of the named intervals.

The independent sides: a recording HTTP proxy between the app and its server (it sees the access and refresh tokens the
server issued to the app, which nothing else outside the app can read, and every sync answer the agent fetched), a
matrix-nio peer from the tools' environment (the other user of an encrypted room: it encrypts, decrypts and holds the
room keys), the server's API, the unified log read with /usr/bin/log, and the file the app writes.

Export Logs needs a file chosen. A test copy that has `FABRIC_SUITE_CHOOSE` writes it into a folder of the row's with no
panel; with a bundle built before that, the rows drive the system's save panel only through Accessibility by the app's
pid (they set its name field and press its Save button; no keystroke and no click goes anywhere), and point it at the
row's own folder through the instance identity's own defaults (`NSNavLastRootDirectory`), which they remove afterwards.
"""

from __future__ import annotations

import base64
import http.client
import http.server
import io
import json
import os
import queue
import re
import secrets
import struct
import subprocess
import threading
import time
import urllib.parse
import zlib
from datetime import datetime
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row

# The tests channel every test copy is compiled as, whose identifier is its log subsystem.
SUBSYSTEM = kit.SUBSYSTEM
VENV_PYTHON = kit.TOOLS / "venv" / "bin" / "python"
EXPORT_BUTTON = "Export Logs…"
PRIVATE_LOGGING = {SUBSYSTEM: {"DEFAULT-OPTIONS": {"Level": {"Enable": "Debug", "Persist": "Debug"},
                                                   "Enable-Private-Data": True}}}


# MARK: A recording proxy in front of the server


class RecordingProxy:
    """Forwards every request on its own port to the row's server and records what passed: the bearer tokens of the
    requests, the access and refresh tokens of the server's answers, and the sync answers with when they were sent. The
    app signs in at the proxy's address, so the app and the agent talk to the server only through it."""

    def __init__(self, port: int, upstream_port: int):
        self.port = port
        self.url = f"http://127.0.0.1:{port}"
        self.upstream_port = upstream_port
        self.lock = threading.Lock()
        self.bearers: set = set()
        self.issued: Dict[str, set] = {"access_token": set(), "refresh_token": set()}
        self.syncs: List[Dict[str, Any]] = []
        proxy = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def forward(self) -> None:
                proxy.forward(self)

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = do_HEAD = forward

        class Server(http.server.ThreadingHTTPServer):
            daemon_threads = True

            def handle_error(self, request: Any, client_address: Any) -> None:
                return  # a client that drops its connection (the app quitting) is not news

        self.server = Server(("127.0.0.1", port), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def forward(self, handler: http.server.BaseHTTPRequestHandler) -> None:
        length = int(handler.headers.get("Content-Length") or 0)
        body = handler.rfile.read(length) if length else None
        headers = {k: v for k, v in handler.headers.items() if k.lower() not in ("host", "connection", "keep-alive")}
        authorization = handler.headers.get("Authorization", "")
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(handler.path).query)
        started = time.monotonic()
        with self.lock:
            if authorization.lower().startswith("bearer "):
                self.bearers.add(authorization[7:].strip())
            for token in query.get("access_token", []):
                self.bearers.add(token)
        upstream = http.client.HTTPConnection("127.0.0.1", self.upstream_port, timeout=600)
        try:
            upstream.request(handler.command, handler.path, body=body, headers=headers)
            response = upstream.getresponse()
            data = response.read()
        except OSError as error:
            handler.send_error(502, f"upstream: {error}")
            return
        finally:
            upstream.close()
        self.record(handler.path, data, started)
        # send_response_only, not send_response: the server's own Date and Server headers pass through, once each
        # (the app's homeserver clock reads Date, and a doubled one is unreadable).
        handler.send_response_only(response.status, response.reason)
        for key, value in response.getheaders():
            if key.lower() not in ("transfer-encoding", "connection", "content-length", "keep-alive"):
                handler.send_header(key, value)
        handler.send_header("Content-Length", str(len(data)))
        handler.end_headers()
        if handler.command != "HEAD":
            handler.wfile.write(data)

    def record(self, path: str, data: bytes, started: float) -> None:
        text = data.decode("utf-8", errors="replace")
        with self.lock:
            for key in self.issued:
                for value in re.findall(rf'"{key}"\s*:\s*"([^"]+)"', text):
                    self.issued[key].add(value)
            if "/sync" in urllib.parse.urlsplit(path).path:
                self.syncs.append({"asked": started, "answered": time.monotonic(), "path": path, "body": text})

    def secrets(self) -> Dict[str, set]:
        with self.lock:
            return {"access token": set(self.issued["access_token"]) | set(self.bearers),
                    "refresh token": set(self.issued["refresh_token"])}

    def delivered(self, event_ids: List[str], since: float) -> Optional[float]:
        """When a sync answer sent after `since` first held every one of `event_ids` and a later sync request followed
        it (the client took the batch in and asked for the next one); None until then."""
        with self.lock:
            syncs = list(self.syncs)
        found = [s for s in syncs if s["answered"] >= since and all(e in s["body"] for e in event_ids)]
        if not found:
            # the events may come in two batches: take the answer that held the last of them
            last = 0.0
            for event in event_ids:
                holding = [s["answered"] for s in syncs if s["answered"] >= since and event in s["body"]]
                if not holding:
                    return None
                last = max(last, min(holding))
            answered = last
        else:
            answered = found[0]["answered"]
        return answered if any(s["asked"] > answered for s in syncs) else None

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


class Address:
    """What `steps.sign_in` reads of a server: its address."""

    def __init__(self, url: str):
        self.url = url


# MARK: A matrix-nio peer


PEER_SCRIPT = r'''
import asyncio, base64, io, json, sys
from nio import AsyncClient, AsyncClientConfig, MegolmEvent, RoomMessageText, UploadResponse

client = None
seen = []
sync_task = None


def on_text(room, event):
    seen.append({"room": room.room_id, "sender": event.sender, "body": event.body, "event_id": event.event_id,
                 "decrypted": bool(getattr(event, "decrypted", False))})


def on_undecrypted(room, event):
    seen.append({"room": room.room_id, "sender": event.sender, "body": None, "event_id": event.event_id,
                 "decrypted": False})


async def until(predicate, rounds=600):
    for _ in range(rounds):
        if predicate():
            return True
        await asyncio.sleep(0.1)
    return False


async def handle(cmd, a):
    global client, sync_task
    if cmd == "login":
        config = AsyncClientConfig(encryption_enabled=True, store_sync_tokens=True)
        client = AsyncClient(a["base"], a["user_id"], device_id=a["device_id"], store_path=a["store"], config=config)
        client.restore_login(a["user_id"], a["device_id"], a["token"])
        client.add_event_callback(on_text, RoomMessageText)
        client.add_event_callback(on_undecrypted, MegolmEvent)
        if client.should_upload_keys:
            await client.keys_upload()
        await client.sync(timeout=0, full_state=True)
        sync_task = asyncio.ensure_future(client.sync_forever(timeout=2000, loop_sleep_time=100))
        return {"device_id": client.device_id}
    if cmd == "cross_sign":
        # The user publishes a cross-signing identity that signs this device (EI's trust driver, Tests/Peers/EI), so a
        # client that shares room keys only with devices their owner signed sends this one its keys.
        import importlib.util
        spec = importlib.util.spec_from_file_location("ext_ei_trust", a["module"])
        trust = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(trust)
        shim = type("Shim", (), {})()
        shim.client = client
        identity = await trust.ext_ei_xsign_bootstrap(shim, {"password": a["password"]})
        await trust.ext_ei_xsign_sign_device(shim, {"device_id": client.device_id})
        return identity
    if cmd == "create_room":
        state = [{"type": "m.room.encryption", "state_key": "",
                  "content": {"algorithm": "m.megolm.v1.aes-sha2"}}] if a["encrypted"] else []
        answer = await client.room_create(name=a["name"], invite=a["invite"], initial_state=state)
        room = answer.room_id
        await until(lambda: room in client.rooms)
        return {"room": room}
    if cmd == "send":
        room = a["room"]
        await until(lambda: room in client.rooms)
        if client.rooms[room].encrypted:
            await client.joined_members(room)
            if client.should_query_keys:
                await client.keys_query()
            missing = client.get_missing_sessions(room)
            if missing:
                await client.keys_claim(missing)
        answer = await client.room_send(room, "m.room.message", a["content"], ignore_unverified_devices=True)
        return {"event_id": answer.event_id, "encrypted": client.rooms[room].encrypted}
    if cmd == "upload":
        data = base64.b64decode(a["data"])
        answer, _ = await client.upload(io.BytesIO(data), content_type=a["type"], filename=a["name"], filesize=len(data))
        if not isinstance(answer, UploadResponse):
            raise RuntimeError(f"upload refused: {answer}")
        return {"url": answer.content_uri}
    if cmd == "texts":
        return {"texts": [s for s in seen if s["room"] == a["room"]]}
    if cmd == "keys":
        inbound = [{"room": s.room_id, "session_id": s.id, "export": s.export_session(s.first_known_index)}
                   for s in client.olm.inbound_group_store]
        outbound = [{"room": room, "session_id": s.id, "key": s.session_key}
                    for room, s in client.olm.outbound_group_sessions.items()]
        return {"inbound": inbound, "outbound": outbound}
    raise RuntimeError(f"unknown command {cmd}")


async def main():
    loop = asyncio.get_running_loop()
    reader = asyncio.StreamReader()
    await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
    while True:
        line = await reader.readline()
        if not line:
            break
        request = json.loads(line)
        try:
            result = {"id": request["id"], "ok": True, "result": await handle(request["cmd"], request.get("args", {}))}
        except Exception as error:
            result = {"id": request["id"], "ok": False, "error": f"{type(error).__name__}: {error}"}
        sys.stdout.write(json.dumps(result) + "\n")
        sys.stdout.flush()
    if client:
        await client.close()


asyncio.run(main())
'''


class NioPeer:
    """`user` on a fresh device of its own in a matrix-nio client (the tools' environment), driven over JSON lines: it
    creates rooms, sends in plain and encrypted rooms, and reports what it received and decrypted."""

    def __init__(self, t: Row, user: matrix.User, name: str = "peer"):
        if not VENV_PYTHON.exists():
            raise kit.SetupError(f"no matrix-nio environment at {VENV_PYTHON}; link .tools as docs/WORKING.md says")
        self.t = t
        folder = t.folder / name
        folder.mkdir(parents=True, exist_ok=True)
        script = folder / "peer.py"
        script.write_text(PEER_SCRIPT)
        own = matrix.login(user.base, user.localpart, user.password, f"NIO{secrets.token_hex(3).upper()}")
        self.user, self.token, self.device = own, own.token, own.device_id
        self.process = subprocess.Popen([str(VENV_PYTHON), "-I", str(script)], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=open(folder / "peer.log", "w"), text=True,
                                        cwd=str(folder))
        self.answers: "queue.Queue[Dict[str, Any]]" = queue.Queue()
        self.next_id = 0
        threading.Thread(target=self._read, daemon=True).start()
        (folder / "store").mkdir(exist_ok=True)
        self.call("login", base=user.base, user_id=user.user_id, device_id=self.device, token=self.token,
                  store=str(folder / "store"))

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            if line.startswith("{"):
                self.answers.put(json.loads(line))

    def call(self, cmd: str, timeout: float = 120, **args: Any) -> Dict[str, Any]:
        self.next_id += 1
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps({"id": self.next_id, "cmd": cmd, "args": args}) + "\n")
        self.process.stdin.flush()
        try:
            answer = self.answers.get(timeout=timeout)
        except queue.Empty:
            raise Fail(f"the nio peer did not answer {cmd} within {timeout:g} s") from None
        if not answer.get("ok"):
            raise Fail(f"the nio peer's {cmd} failed: {answer.get('error')}")
        return answer["result"]

    def create_room(self, name: str, invite: List[str], encrypted: bool) -> str:
        return self.call("create_room", name=name, invite=invite, encrypted=encrypted)["room"]

    def send_text(self, room: str, body: str) -> str:
        return self.call("send", room=room, content={"msgtype": "m.text", "body": body})["event_id"]

    def send_file(self, room: str, name: str, data: bytes, mimetype: str, image: Optional[Tuple[int, int]] = None) -> str:
        url = self.call("upload", name=name, type=mimetype, data=base64.b64encode(data).decode())["url"]
        info: Dict[str, Any] = {"mimetype": mimetype, "size": len(data)}
        content: Dict[str, Any] = {"msgtype": "m.file", "body": name, "filename": name, "url": url, "info": info}
        if image:
            content["msgtype"] = "m.image"
            info["w"], info["h"] = image
        return self.call("send", room=room, content=content)["event_id"]

    def received(self, room: str) -> List[Dict[str, Any]]:
        return self.call("texts", room=room)["texts"]

    def keys(self) -> Dict[str, Any]:
        return self.call("keys")

    def cross_sign(self, password: str) -> Dict[str, Any]:
        """Publishes a cross-signing identity of the peer's user that signs this device (EI's trust driver)."""
        return self.call("cross_sign", password=password, module=str(kit.REPO / "Tests" / "Peers" / "EI" / "ext_ei_trust.py"))

    def close(self) -> None:
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(10)
            except subprocess.TimeoutExpired:
                self.process.kill()


def png(width: int = 48, height: int = 32) -> bytes:
    """A small RGB PNG with a gradient, so a decoder has real pixels to decode."""
    raw = b"".join(b"\x00" + b"".join(bytes((x * 5 % 256, y * 7 % 256, 128)) for x in range(width))
                   for y in range(height))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


# MARK: The app's Export Logs


CHOOSER = "FABRIC_SUITE_CHOOSE"


def chooser_env(t: Row) -> Dict[str, str]:
    """The launch setting under which a test copy answers a save request by writing into a folder of the row's, with no
    panel (`FABRIC_SUITE_CHOOSE`), when the row's bundle has it; nothing for a bundle built before it, whose Export Logs
    then goes through the real save panel driven by Accessibility (`export_logs`)."""
    executable = t.bundle / "Contents" / "MacOS" / "Fabric"
    if kit.run(["/usr/bin/grep", "-q", "-a", CHOOSER, str(executable)], check=False, timeout=120).returncode != 0:
        return {}
    folder = t.folder / "choose"
    folder.mkdir(exist_ok=True)
    return {CHOOSER: str(folder)}


def export_logs(t: Row, app: kit.App, folder: Path, env: Dict[str, str]) -> Tuple[Path, str, float]:
    """Help > Export Logs…, then the sheet's Export Logs… button. An app launched with `env` from `chooser_env` writes
    the file into its chooser folder under the suggested name, and no panel shows. Otherwise the real save panel is
    driven through Accessibility by the app's pid (no keystroke anywhere): it opens in `folder` (the instance identity's
    own `NSNavLastRootDirectory`, removed afterwards), its name field is set and its Save button pressed. Returns the
    file, the sheet's result sentence and the seconds the export took after the choice."""
    folder.mkdir(parents=True, exist_ok=True)
    panel = CHOOSER not in env
    if panel:
        name = f"exported-{secrets.token_hex(3)}.txt"
        target = folder / name
        kit.run(["/usr/bin/defaults", "write", t.identity, "NSNavLastRootDirectory", "-string", str(folder)])
    else:
        target = Path(env[CHOOSER]) / "fabric-logs.txt"
        target.unlink(missing_ok=True)
    try:
        app.menu(f"Help/{EXPORT_BUTTON}")
        app.wait_for("the Export Logs sheet", 30, role="AXButton", exact=EXPORT_BUTTON)
        app.press(f"role=AXButton;exact={EXPORT_BUTTON}")
        if panel:
            field = app.wait_for("the save panel's name field holding fabric-logs.txt", 60, role="AXTextField",
                                 label="fabric-logs")
            app.set(f"path={field['path']}", name)
            app.wait_for(f"the name field to hold {name}", 15, role="AXTextField", label=name)
            app.press("role=AXButton;exact=Save")
        chosen = time.monotonic()

        def result() -> Optional[str]:
            return next((text for text in app.texts() if text.startswith("Wrote ") or "could not" in text
                         or "did not let Fabric" in text or "longer than expected" in text), None)

        sentence = t.wait("the sheet to state how the export ended", result, 420, interval=1.0)
        took = time.monotonic() - chosen
        if not target.exists():
            found = [n.get("value") or n.get("title") for n in app.tree() if n["role"] in ("AXPopUpButton", "AXStaticText")]
            raise Fail(f"the sheet says “{sentence}”, but there is no file {target}; the window shows {found[:20]}")
        t.note("the file was chosen " + ("in the real save panel, driven through Accessibility" if panel
                                          else f"by the test copy's chooser folder ({CHOOSER}); no panel showed"))
        if app.find(role="AXButton", exact="Close"):
            app.press("role=AXButton;exact=Close")
        return target, sentence, took
    finally:
        if panel:
            kit.run(["/usr/bin/defaults", "delete", t.identity, "NSNavLastRootDirectory"], check=False)


def export_lines(path: Path) -> List[List[str]]:
    return [line.split("\t") for line in path.read_text(errors="replace").splitlines() if line]


def export_contents(path: Path) -> str:
    """What an exported file holds, in a sentence: its lines, the time they span, and for each of its tab-separated
    fields with few distinct values (the process, the category, the level) how many lines carry each value, so the row
    says what is in the file and not only what is not."""
    rows = export_lines(path)
    if not rows:
        return "no line"
    width = max(len(r) for r in rows)
    parts = [f"{len(rows)} lines of {width} tab-separated fields, from {rows[0][0][:23]} to {rows[-1][0][:23]}"]
    for index in range(1, width):
        values: Dict[str, int] = {}
        for r in rows:
            if index < len(r):
                values[r[index]] = values.get(r[index], 0) + 1
        if 1 < len(values) <= 30 or (len(values) == 1 and index < width - 1):
            top = sorted(values.items(), key=lambda kv: -kv[1])[:8]
            parts.append(f"field {index + 1}: " + ", ".join(f"{k or '(empty)'} {n}" for k, n in top)
                         + (f" and {len(values) - 8} more" if len(values) > 8 else ""))
    masked = sum(1 for r in rows if "<private>" in r[-1])
    parts.append(f"{masked} lines print a value as <private>")
    return "; ".join(parts)


# MARK: The unified log


def log_show(since: datetime, predicate: str, signposts: bool = False, timeout: float = 600) -> List[Dict[str, Any]]:
    """/usr/bin/log show over `predicate` since `since`, every level (signposts too with `signposts`), as ndjson."""
    command = ["/usr/bin/log", "show", "--start", since.strftime("%Y-%m-%d %H:%M:%S"), "--style", "ndjson", "--info",
               "--debug"] + (["--signpost"] if signposts else []) + ["--predicate", predicate]
    result = kit.run(command, check=False, timeout=timeout)
    entries = []
    for line in result.stdout.splitlines():
        if line.startswith("{"):
            try:
                entries.append(json.loads(line))
            except json.JSONDecodeError:
                continue
    return entries


def pids_predicate(pids: List[int]) -> str:
    return "(" + " OR ".join(f"processID == {pid}" for pid in sorted(set(pids))) + ")"


class AgentPids:
    """Samples the instance's agent job's pid twice a second, so every agent process of the row is known later."""

    def __init__(self, t: Row):
        self.t = t
        self.pids: set = set()
        self.running = True
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _run(self) -> None:
        while self.running:
            pid = self.t.agent_pid()
            if pid:
                self.pids.add(pid)
            time.sleep(0.5)

    def stop(self) -> None:
        self.running = False
        self.thread.join(5)


# MARK: Secrets and the forms a log might carry them in


def byte_forms(raw: bytes) -> Dict[str, str]:
    """`raw` as hex and as standard and URL-safe base64, each at the three alignments it can have inside a longer
    base64 run (only the characters that depend on `raw` alone)."""
    forms = {"hex": raw.hex()}
    for shift in range(3):
        for name, encode in (("base64", base64.b64encode), ("base64url", base64.urlsafe_b64encode)):
            text = encode(b"\0" * shift + raw).decode()
            start, end = ((shift + 2) // 3) * 4, ((shift + len(raw)) // 3) * 4
            forms[f"{name}+{shift}"] = text[start:end]
    return forms


def text_forms(secret: str) -> Dict[str, str]:
    forms = {"as is": secret, "URL-encoded": urllib.parse.quote(secret, safe=""),
             "form-encoded": urllib.parse.quote_plus(secret), "JSON-escaped": json.dumps(secret)[1:-1]}
    forms.update(byte_forms(secret.encode()))
    return forms


class Scan:
    """The known secrets and user texts of a row, each in every form a log line might carry it, and the places one was
    found."""

    def __init__(self) -> None:
        self.needles: List[Tuple[str, str, str, bool]] = []  # (what, form, text, case-insensitive)
        self.kinds: Dict[str, int] = {}

    def add(self, what: str, secret: str) -> None:
        self._add(what, text_forms(secret))

    def add_bytes(self, what: str, raw: bytes) -> None:
        self._add(what, byte_forms(raw))

    def _add(self, what: str, forms: Dict[str, str]) -> None:
        seen = set()
        for form, text in forms.items():
            if len(text) < 12 or text in seen:
                continue
            seen.add(text)
            self.needles.append((what, form, text, not form.startswith("base64")))
        self.kinds[what] = self.kinds.get(what, 0) + 1

    def find(self, text: str) -> List[Tuple[str, str]]:
        lower = text.lower()
        return [(what, form) for what, form, needle, loose in self.needles
                if needle in text or (loose and needle.lower() in lower)]


def key_material(keys: Dict[str, Any]) -> List[Tuple[str, bytes, str]]:
    """The Megolm session keys the nio peer holds: (label, the 128-byte ratchet, the exported key as text)."""
    found = []
    for entry in keys["inbound"]:
        data = base64.b64decode(entry["export"] + "=" * (-len(entry["export"]) % 4))
        found.append((f"room key {entry['session_id'][:8]}… (export)", data[5:133], entry["export"]))
    for entry in keys["outbound"]:
        data = base64.b64decode(entry["key"] + "=" * (-len(entry["key"]) % 4))
        found.append((f"room key {entry['session_id'][:8]}… (session key)", data[5:133], entry["key"]))
    return found


def app_session_prefix(keys: Dict[str, Any], t: Row) -> str:
    """The label prefix of the app's own session among `key_material(keys)`: the first 8 characters of its ID, kept by
    the row when the app's encrypted message reached the server (empty when it never did, which matches nothing)."""
    session = getattr(t, "app_session", "")
    return f"room key {session[:8]}…" if session else "\0"


def private_bundle(t: Row) -> None:
    """Gives the row's own bundle copy OSLogPreferences that keep debug entries and show private values of the
    subsystem, as a developer's Mac with private data enabled shows them, and signs the copy again. It changes nothing
    on the Mac: the preferences live in this copy's Info.plist and apply to its processes alone.

    Then shows that it took: the copy's executable, given a refused role argument, logs that argument as a private
    value and exits before any role code runs; the unified log must show the argument in clear. The executable starts
    with the row's data root, keychain run and agent label, as every launch of the row does: without them the copy
    refuses earlier, at its isolation check ("refused to start"), and never reads its arguments."""
    info = t.bundle / "Contents" / "Info.plist"
    kit.run(["/usr/bin/plutil", "-replace", "OSLogPreferences", "-json", json.dumps(PRIVATE_LOGGING), str(info)])
    kit.run([str(kit.REPO / "scripts" / "bundle.sh"), "sign", str(t.bundle)], timeout=300)
    canary = f"role-canary-{secrets.token_hex(4)}"
    isolation = {"FABRIC_DATA_ROOT": str(t.root), "FABRIC_KEYCHAIN_RUN": t.keychain_run, "FABRIC_AGENT_LABEL": t.instance.label}
    t.refuse_unless_contained(isolation)
    since = datetime.now()
    probe = subprocess.Popen([str(t.bundle / "Contents" / "MacOS" / "Fabric"), canary], stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env={**os.environ, **isolation})
    try:
        probe.wait(180)  # a freshly signed executable's first start waits for the system's code check
    except subprocess.TimeoutExpired:
        probe.kill()
        t.note("the copy's executable had not exited 180 s after it was started with a refused role argument; stopped it")
    try:
        refused = t.wait("the refused role argument in the unified log",
                         lambda: [e.get("eventMessage", "") for e in
                                  log_show(since, f'processID == {probe.pid} AND subsystem == "{SUBSYSTEM}" AND '
                                                  'eventMessage CONTAINS "refused role argument"', timeout=120)
                                  if e.get("eventMessage")], 120, interval=3)
    except Fail:
        said = [e.get("eventMessage", "") for e in log_show(since, f"processID == {probe.pid}", timeout=120) if e.get("eventMessage")]
        raise Fail(f"the copy started with a refused role argument (pid {probe.pid}, exit {probe.returncode}) logged no "
                   f"refused role argument; it logged: {said[-3:] or 'nothing'}") from None
    t.check(any(canary in line for line in refused),
            f"private values of the row's processes are shown: the copy logged its refused argument as “{refused[-1]}”")


def send_from_app(t: Row, app: kit.App, room: str, author: matrix.User, text: str) -> str:
    """Types `text` into the open conversation's composer and presses Send (Accessibility); returns the event the server
    holds. When the server never gets it, fails with what the window shows of the message's row."""
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")
    try:
        found = t.wait(f"“{text}” on the server", lambda: [m for m in author.texts(room) if m["body"] == text]
                       or [e for e in author.messages(room) if e.get("type") == "m.room.encrypted"
                           and e.get("sender") == author.user_id and e.get("event_id") not in t.seen_events], 90)
    except Fail as failure:
        rows = [n for n in app.tree() if text in " ".join(str(n.get(k, "")) for k in ("title", "description", "value"))
                and n["role"] != "AXTextArea"]
        near = [" / ".join(str(n.get(k)) for k in ("role", "description", "value", "help") if n.get(k)) for n in rows][:4]
        raise Fail(f"{failure}; the window shows the message as: {near or 'nothing'}") from None
    event = found[0]["event_id"]
    t.seen_events.add(event)
    return event


def open_room(t: Row, app: kit.App, name: str) -> None:
    steps.wait_shows_anywhere(t, app, name, timeout=60)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 30, role="AXTextArea", label="Message")


# MARK: Rows


@row("J2", "No secret and no message text in an exported log", unlocked=True)
def j2(t: Row) -> None:
    server = t.server()
    proxy = RecordingProxy(t.instance.port_base + 9, server.port)
    peer: Optional[NioPeer] = None
    agents = AgentPids(t)
    t.seen_events = set()
    problems: List[str] = []
    try:
        alice, bob = server.register("alice"), server.register("bob")
        nonce = "q" + secrets.token_hex(5)
        display = f"Jtwo Person {nonce}"
        alice.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(alice.user_id)}/displayname", {"displayname": display})
        private_bundle(t)
        t.note("the row's bundle copy carries OSLogPreferences that keep debug entries and show private values of "
               f"{SUBSYSTEM} (signed again); no setting of the Mac changed")
        t.leak_scan = kit.LeakScan(t, prepared=True)
        app = t.launch()
        device = steps.sign_in(t, app, Address(proxy.url), alice)
        t.leak_scan.mark()
        t.wait("the app's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
        peer = NioPeer(t, bob)
        identity = peer.cross_sign(bob.password)
        t.note(f"bob published a cross-signing identity (master {identity['master'][:8]}…) that signs his nio device, so "
               f"the app shares its own room key with it and the scan below can look for a key the app made")
        plain_name, secret_name = f"Plain room {nonce} one", f"Secret room {nonce} two"
        plain = peer.create_room(plain_name, [alice.user_id], encrypted=False)
        alice.join(plain)
        sealed = peer.create_room(secret_name, [alice.user_id], encrypted=True)
        alice.join(sealed)
        texts = {key: f"j2 {key} {nonce} {secrets.token_hex(3)}" for key in
                 ("plain from the app", "plain to the app", "encrypted from the app", "encrypted to the app",
                  "plain to the agent", "encrypted to the agent")}
        file_name = f"jtwo-file-{nonce}.txt"

        # The app open: both directions in a plain and an encrypted room, and a file.
        open_room(t, app, plain_name)
        send_from_app(t, app, plain, alice, texts["plain from the app"])
        peer.send_text(plain, texts["plain to the app"])
        peer.send_file(plain, file_name, f"contents {nonce}".encode(), "text/plain")
        steps.wait_transcript_shows(t, app, plain_name, texts["plain to the app"], timeout=60)
        open_room(t, app, secret_name)
        try:
            event = send_from_app(t, app, sealed, alice, texts["encrypted from the app"])
            raw = [e for e in bob.messages(sealed) if e.get("event_id") == event]
            t.check(bool(raw) and raw[0]["type"] == "m.room.encrypted" and texts["encrypted from the app"] not in json.dumps(raw),
                    f"the app's message in “{secret_name}” is m.room.encrypted on the server, its text nowhere in the event")
            app_session = raw[0].get("content", {}).get("session_id", "")
            t.app_session = app_session
            t.wait("the app's room key at bob's cross-signed nio device",
                   lambda: any(e["session_id"] == app_session for e in peer.keys()["inbound"]), 60)
            t.note(f"bob's nio device holds the app's own room key (session {app_session[:8]}…), which the scan looks for")
        except Fail as failure:
            # Keep going: the log scan below is the row's point, and a send that never left is still in the app's logs.
            problems.append(f"the app's encrypted message never reached the server: {failure}")
            t.note(f"PROBLEM: {problems[-1]}")
        peer.send_text(sealed, texts["encrypted to the app"])
        steps.wait_transcript_shows(t, app, secret_name, texts["encrypted to the app"], timeout=60)
        t.note("the app showed the peer's plain and encrypted messages")

        # Only the background agent: the peer sends in both rooms.
        t.wait("the agent's launchd job to run", t.agent_pid, 60)
        app.quit(timeout=120)
        t.wait("the agent to hold the account store",
               lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 90)
        quit_at = time.monotonic()
        to_agent = [peer.send_text(plain, texts["plain to the agent"]),
                    peer.send_text(sealed, texts["encrypted to the agent"])]
        t.wait("the agent to fetch both messages and ask for the next sync batch",
               lambda: proxy.delivered(to_agent, quit_at), 90)
        t.note("with the app closed the agent fetched the peer's plain and encrypted messages through the proxy and went "
               "on to its next sync request")

        # Export through the app.
        choose = chooser_env(t)
        second = t.launch(extra_env=choose)
        t.wait("the relaunched app to hold the account store", lambda: set(t.store_writers()) == {second.pid}, 90)
        t.leak_scan.mark()
        exported, sentence, took = export_logs(t, second, t.folder / "export", choose)
        t.note(f"Export Logs: “{sentence}” ({took:.1f} s after the file was chosen), {exported.stat().st_size} bytes")
    finally:
        agents.stop()
        proxy.stop()
    keys = peer.keys()
    peer.close()

    scan = Scan()
    scan.add("the password", alice.password)
    issued = proxy.secrets()
    for kind, values in issued.items():
        for value in values:
            scan.add(f"the app's {kind}", value)
    scan.add("the runner's access token of alice", alice.token)
    scan.add("the peer's access token", peer.token)
    for key, text in texts.items():
        scan.add(f"message “{key}”", text)
    scan.add("the display name", display)
    scan.add("the plain room's name", plain_name)
    scan.add("the encrypted room's name", secret_name)
    scan.add("the file name", file_name)
    for label, ratchet, exported_key in key_material(keys):
        scan.add_bytes(label, ratchet)
        scan.add(label, exported_key)
    t.note(f"secrets looked for: the password, {len(issued['access token'])} access token(s) the app used, "
           f"{len(issued['refresh token'])} refresh token(s) the server issued, {len(key_material(keys))} Megolm room "
           f"key(s), 6 message bodies, the display name, two room names and a file name; {len(scan.needles)} forms in all "
           f"(as is, URL- and form-encoded, JSON-escaped, hex, base64 and base64url at every alignment)")
    own = [label for label, _, _ in key_material(keys) if app_session_prefix(keys, t) in label]
    t.check(bool(own), "the scan looks for the room key the app itself made (its session, as bob's nio device received it)")
    t.note("not looked for here: a recovery key and the app's identity keys, which no outside side holds; the in-process "
           "RunSecretsLogCapabilityTests searches every log line for those")

    leaks: List[str] = []
    lines = exported.read_text(errors="replace").splitlines()
    t.note(f"what the exported file holds: {export_contents(exported)}")
    for number, line in enumerate(lines, 1):
        for what, form in scan.find(line):
            leaks.append(f"export line {number}: {what} ({form}): {line[:200]}")
    pids = [app.pid, second.pid, *agents.pids]
    # The read counts only when both launches' debug markers came back in clear (`kit.LeakScan`): an empty or partial
    # `log show` fails instead of reading as "private values shown" over nothing.
    entries = t.leak_scan.checked_entries(pids)
    hidden = sum(e["eventMessage"].count("<private>") for e in entries if e.get("subsystem") == SUBSYSTEM)
    shown_private = "private values shown" if hidden == 0 else f"{hidden} of Fabric's values still printed as <private>"
    for entry in entries:
        for what, form in scan.find(entry["eventMessage"]):
            leaks.append(f"unified log, pid {entry['processID']} [{entry.get('subsystem')}/{entry.get('category')}] "
                         f"{entry.get('messageType')}: {what} ({form}): {entry['eventMessage'][:200]}")
    byte_runs = [e for e in entries if e.get("subsystem") == SUBSYSTEM
                 and re.search(r"\[(\d{1,3}, ){15,}\d{1,3}\]", e["eventMessage"])]
    for entry in byte_runs[:3]:
        t.note(f"an entry prints a run of 16 or more byte values (key-shaped, not one of the known secrets): "
               f"[{entry.get('category')}] {entry['eventMessage'][:220]}")
    t.note(f"{len(lines)} exported lines and {len(entries)} unified-log entries (debug and info included, {shown_private}) "
           f"of the app (pids {app.pid}, {second.pid}) and the agent (pids {sorted(agents.pids)}) scanned")
    # /usr/bin/log logs its own arguments, which hold the row's own queries.
    elsewhere = [e for e in log_show(t.wall_start, f'eventMessage CONTAINS "{nonce}"')
                 if e.get("processID") not in pids and "eventMessage" in e and e.get("subsystem") != "com.apple.log"]
    for entry in elsewhere[:10]:
        t.note(f"another process logged the row's text: {entry.get('processImagePath')} "
               f"[{entry.get('subsystem')}/{entry.get('category')}]: {entry['eventMessage'][:160]}")
    if not elsewhere:
        t.note(f"no other process of the Mac logged any of the row's texts (all carry “{nonce}”)")
    if leaks:
        problems.append(f"{len(leaks)} secrets or user texts in the logs: " + " | ".join(leaks[:12]))
    else:
        t.note("none of them, in any form, is in the exported file or in the unified log")
    if problems:
        raise Fail("; ".join(problems))


@row("J3", "Export Logs writes a file that includes the background agent's entries", unlocked=True)
def j3(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    agents = AgentPids(t)
    try:
        choose = chooser_env(t)
        app = t.launch(extra_env=choose)
        steps.sign_in(t, app, server, alice)
        room = bob.create_room(f"Export room {secrets.token_hex(2)}", invite=[alice.user_id])
        alice.join(room)
        t.wait("the agent's launchd job to run", t.agent_pid, 60)
        t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 60)
        agent = t.agent_pid()
        t.wait(f"an entry of the agent (pid {agent}) in the unified log",
               lambda: log_show(t.wall_start, f"processID == {agent} AND subsystem == \"{SUBSYSTEM}\"", timeout=120),
               120, interval=5)
        exported, sentence, took = export_logs(t, app, t.folder / "export", choose)
    finally:
        agents.stop()
    lines = export_lines(exported)
    t.note(f"the sheet said “{sentence}” {took:.1f} s after the file was chosen; {exported} holds {len(lines)} lines")
    match = re.match(r"Wrote (\d+) log lines to (.+)\.$", sentence)
    t.check(bool(match) and int(match.group(1)) == len(lines) and match.group(2) == exported.name,
            f"the sheet's count and file name match the file ({len(lines)} lines, {exported.name})")
    malformed = [line for line in lines if len(line) != 6 or not re.match(r"\d{4}-\d\d-\d\dT[\d:.]+Z$", line[0])
                 or not line[1].isdigit()]
    t.check(lines and not malformed, f"every line has six tab-separated fields: UTC time, pid, process, category, level, "
                                     f"message ({len(malformed)} malformed{': ' + str(malformed[0])[:200] if malformed else ''})")
    by_pid: Dict[int, int] = {}
    for line in lines:
        by_pid[int(line[1])] = by_pid.get(int(line[1]), 0) + 1
    t.check(by_pid.get(app.pid, 0) > 0, f"{by_pid.get(app.pid, 0)} lines of the app (pid {app.pid})")
    agent_lines = {pid: count for pid, count in by_pid.items() if pid in agents.pids}
    others = {pid: count for pid, count in by_pid.items() if pid != app.pid and pid not in agents.pids}
    if others:
        t.note(f"{sum(others.values())} lines of {len(others)} other processes of the subsystem (earlier runs and other "
               f"instances: the export read every process of {SUBSYSTEM} of the last 24 hours)")
    categories = sorted({line[3] for line in lines if int(line[1]) in agents.pids})
    t.check(bool(agent_lines), f"lines of the background agent: {agent_lines or 'none'} (agent pids seen: "
                               f"{sorted(agents.pids)}); categories {', '.join(categories)}")
    answered = [e for e in log_show(t.wall_start, pids_predicate(list(agents.pids)) + ' AND eventMessage BEGINSWITH "log export:"') if e.get("eventMessage")]
    t.note("the agent answered the app's request: " + "; ".join(e["eventMessage"] for e in answered)
           if answered else "the agent logged no answer to an export request: the app read every process itself "
                            "(OSLogStore.local())")
    left = sorted(p.name for p in t.root.glob("log-export-*"))
    t.check(not left, f"the export left no exchange file in the data root ({left or 'none'})")


# The requirement's named intervals and the signposts that mark them.
NAMED_INTERVALS = {
    "app launch": ["launch.firstFrame"],
    "sync processing": ["sync.request", "sync.parse", "sync.prepare", "sync.commit"],
    "database transactions": ["store.transaction"],
    "decryption": ["crypto.megolmBatch"],
    "timeline layout": ["timeline.layout"],
    "image decoding": ["media.decode"],
}


def closed_intervals(entries: List[Dict[str, Any]]) -> Dict[str, int]:
    """How many intervals of each name both began and ended, matched by signpost id."""
    begun: Dict[Tuple[str, Any], int] = {}
    closed: Dict[str, int] = {}
    for entry in entries:
        name, kind = entry.get("signpostName"), entry.get("signpostType")
        key = (name, entry.get("signpostID"))
        if kind == "begin":
            begun[key] = begun.get(key, 0) + 1
        elif kind == "end" and begun.get(key):
            begun[key] -= 1
            closed[name] = closed.get(name, 0) + 1
    return closed


@row("J4", "Signposts mark sync processing, transactions, decryption, layout, image decoding and launch", unlocked=True)
def j4(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False, extra_env={"FABRIC_SIGNPOSTS": "on"})
    t.note("launched with FABRIC_SIGNPOSTS=on in the app's own environment; nothing of the Mac changed")
    device = steps.sign_in(t, app, server, alice)
    t.wait("the app's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    peer = NioPeer(t, bob)
    try:
        sealed_name, plain_name = f"Signpost secret {secrets.token_hex(2)}", f"Signpost pictures {secrets.token_hex(2)}"
        sealed = peer.create_room(sealed_name, [alice.user_id], encrypted=True)
        alice.join(sealed)
        plain = peer.create_room(plain_name, [alice.user_id], encrypted=False)
        alice.join(plain)
        open_room(t, app, sealed_name)
        text = f"decrypt me {secrets.token_hex(3)}"
        peer.send_text(sealed, text)
        steps.wait_transcript_shows(t, app, sealed_name, text, timeout=60)
        t.note("the app decrypted and showed the peer's encrypted message")
        open_room(t, app, plain_name)
        picture = f"picture-{secrets.token_hex(2)}.png"
        peer.send_file(plain, picture, png(), "image/png", image=(48, 32))
        predicate = f'processID == {app.pid} AND subsystem == "{SUBSYSTEM}"'
        t.wait("a media.decode interval of the app in the unified log",
               lambda: closed_intervals(log_show(t.wall_start, predicate + ' AND signpostName == "media.decode"',
                                                 signposts=True, timeout=180)).get("media.decode"), 120, interval=5)
    finally:
        peer.close()
    entries = [e for e in log_show(t.wall_start, predicate, signposts=True) if e.get("signpostType")]
    closed = closed_intervals(entries)
    t.note(f"{len(entries)} signposts of the app (pid {app.pid}); closed intervals: "
           + ", ".join(f"{name} {count}" for name, count in sorted(closed.items())))
    missing = []
    for interval, names in NAMED_INTERVALS.items():
        marked = {name: closed.get(name, 0) for name in names}
        if all(marked.values()):
            t.note(f"{interval}: " + ", ".join(f"{name} ×{count}" for name, count in marked.items()))
        else:
            missing.append(f"{interval} ({', '.join(f'{n} ×{c}' for n, c in marked.items())})")
    if missing:
        raise Fail("no closed interval for: " + "; ".join(missing))
