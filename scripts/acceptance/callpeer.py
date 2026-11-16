"""The aiortc call peer of the G rows: `Tests/Peers/calls/call_peer.py` over matrix-nio, signed in as one row user on its
own device, run as a child process that answers JSON lines. Its media is aiortc's (a 440 Hz tone, video frames), its
signalling the v1.19 VoIP module written from the spec; nothing of Fabric's runs in it."""

from __future__ import annotations

import json
import queue
import subprocess
import threading
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

import kit
import matrix

PYTHON = kit.REPO / ".tools" / "venv" / "bin" / "python"
SCRIPT = kit.REPO / "Tests" / "Peers" / "calls" / "call_peer.py"


class CallPeer:
    """One running call peer; `stop()` ends it."""

    def __init__(self, folder: Path, user: matrix.User):
        folder.mkdir(parents=True, exist_ok=True)
        self.user = user
        self.log = open(folder / "call-peer.log", "w")
        self.process = subprocess.Popen(
            [str(PYTHON), "-I", str(SCRIPT), "--transport", "matrix", "--user", user.user_id],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.log, text=True, bufsize=1,
            env={"PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": str(folder), "PATH": "/usr/bin:/bin"})
        self.answers: Dict[int, "queue.Queue[Dict[str, Any]]"] = {}
        self.events: List[Dict[str, Any]] = []
        self.lock = threading.Lock()
        self.next_id = 1
        self.reader = threading.Thread(target=self._read, daemon=True)
        self.reader.start()

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if "event" in message:
                with self.lock:
                    self.events.append(message)
            elif message.get("id") in self.answers:
                self.answers[message["id"]].put(message)

    def send(self, command: str, args: Optional[Dict[str, Any]] = None, timeout: float = 60) -> Dict[str, Any]:
        """Sends one command and returns its result; a refusal or a peer that does not answer in `timeout` fails the row."""
        with self.lock:
            identifier = self.next_id
            self.next_id += 1
            self.answers[identifier] = queue.Queue()
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps({"id": identifier, "cmd": command, "args": args or {}}) + "\n")
        self.process.stdin.flush()
        try:
            answer = self.answers[identifier].get(timeout=timeout)
        except queue.Empty:
            raise kit.Fail(f"the aiortc call peer did not answer {command} within {timeout:g} s") from None
        if not answer.get("ok"):
            raise kit.Fail(f"the aiortc call peer refused {command}: {answer.get('error')}")
        return answer.get("result") or {}

    def matching(self, name: str, predicate: Callable[[Dict[str, Any]], bool] = lambda _: True) -> List[Dict[str, Any]]:
        """The events named `name` so far whose data `predicate` accepts."""
        with self.lock:
            return [e["data"] for e in self.events if e.get("event") == name and predicate(e.get("data") or {})]

    def phase(self, phase: str) -> Callable[[Dict[str, Any]], bool]:
        return lambda data: data.get("phase") == phase

    def stop(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.write(json.dumps({"id": 0, "cmd": "shutdown"}) + "\n")
                self.process.stdin.flush()
                self.process.wait(timeout=10)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()
        self.log.close()


def start(t: kit.Row, server: kit.Server, user: matrix.User, **configure: Any) -> CallPeer:
    """The call peer of `user` on a device of its own, syncing, configured with `configure` (`auto_answer`,
    `send_video`, `accept_tones`); stopped when the row cleans up."""
    device = matrix.login(server.url, user.localpart, user.password, "CALLPEER")
    peer = CallPeer(t.folder / f"call-peer-{user.localpart}", user)
    t.cleanups.append(peer.stop)
    peer.send("login", {"homeserver": server.url, "user_id": device.user_id, "device_id": device.device_id,
                        "access_token": device.token})
    peer.send("configure", {"auto_answer": False, "send_video": False, **configure})
    peer.send("start_sync")
    return peer


def wait_phase(t: kit.Row, peer: CallPeer, phase: str, timeout: float, call_id: Optional[str] = None) -> Dict[str, Any]:
    """The peer's first `call_state` in `phase` (of `call_id` when given)."""
    return t.wait(f"the aiortc peer's call to reach {phase}",
                  lambda: next(iter(peer.matching("call_state", lambda d: d.get("phase") == phase
                                                  and (call_id is None or d.get("call_id") == call_id))), None),
                  timeout)


def call_events(user: matrix.User, room: str, kind: str) -> List[Dict[str, Any]]:
    """Every `m.call.<kind>` event of `room` the server serves `user`, oldest first, from the room's whole history (not
    its newest page). The rows' call rooms are unencrypted, so a call event reads as its own type; a row checking that
    one is absent also finds one it knows is there in the same read."""
    return [e for e in user.history(room) if e.get("type") == f"m.call.{kind}"]
