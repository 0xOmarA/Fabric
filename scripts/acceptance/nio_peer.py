"""matrix-nio as an independent peer for rows that need end-to-end encryption: the repository's own nio peer host
(Tests/Peers/nio/peer_host.py) in the tools' Python, one process per row, driven over JSON lines."""

from __future__ import annotations

import json
import subprocess
import threading
import time
from typing import Any, Dict, List, Optional

import kit
import matrix

PYTHON = kit.TOOLS / "venv" / "bin" / "python"
HOST = kit.REPO / "Tests" / "Peers" / "nio" / "peer_host.py"


class NioHost:
    """One nio peer host; `peer(user)` opens a peer signed in as `user` on a device of its own."""

    def __init__(self, folder):
        if not PYTHON.exists():
            raise kit.SetupError(f"no tools Python at {PYTHON}")
        folder.mkdir(parents=True, exist_ok=True)
        self.log = open(folder / "nio-host.log", "w")
        self.process = subprocess.Popen([str(PYTHON), str(HOST)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=self.log, text=True, cwd=str(folder))
        self.answers: Dict[int, Dict[str, Any]] = {}
        self.events: List[Dict[str, Any]] = []
        self.lock = threading.Condition()
        self.next_id = 0
        self.names = 0
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            try:
                message = json.loads(line)
            except json.JSONDecodeError:
                continue
            with self.lock:
                if "id" in message and "event" not in message:
                    self.answers[message["id"]] = message
                else:
                    self.events.append(message)
                self.lock.notify_all()

    def call(self, peer: str, cmd: str, args: Optional[Dict[str, Any]] = None, timeout: float = 60) -> Dict[str, Any]:
        with self.lock:
            self.next_id += 1
            ident = self.next_id
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps({"id": ident, "peer": peer, "cmd": cmd, "args": args or {}}) + "\n")
        self.process.stdin.flush()
        deadline = time.monotonic() + timeout
        with self.lock:
            while ident not in self.answers:
                left = deadline - time.monotonic()
                if left <= 0 or self.process.poll() is not None:
                    raise kit.Fail(f"the nio peer did not answer {cmd} within {timeout:g} s")
                self.lock.wait(left)
            answer = self.answers.pop(ident)
        if not answer.get("ok"):
            raise kit.Fail(f"the nio peer refused {cmd}: {answer.get('error')}")
        return answer.get("result", {})

    def peer(self, user: matrix.User, device: str = "") -> "NioPeer":
        self.names += 1
        name = f"p{self.names}"
        self.call(name, "open_peer", {})
        self.call(name, "login", {"homeserver": user.base, "user_id": user.user_id, "password": user.password,
                                  "device_name": device or "nio peer"})
        return NioPeer(self, name, user)

    def close(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
                self.process.wait(10)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()
        self.log.close()


class NioPeer:
    """One user on one nio device."""

    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host = host
        self.name = name
        self.user = user
        self.device_id = host.call(name, "whoami")["device_id"]

    def call(self, cmd: str, args: Optional[Dict[str, Any]] = None, timeout: float = 60) -> Dict[str, Any]:
        return self.host.call(self.name, cmd, args, timeout)

    def sync(self) -> Dict[str, Any]:
        return self.call("sync_once", {"timeout_ms": 0})

    def create_room(self, name: str, invite: List[str], encrypted: bool) -> str:
        return self.call("create_room", {"name": name, "invite": invite, "encrypted": encrypted})["room_id"]

    def send_text(self, room: str, body: str) -> str:
        """Sends `body`, encrypted when the room is: nio first syncs and queries and claims the keys it needs, and
        encrypts for every device of the members, verified or not."""
        self.sync()
        return self.call("send_text", {"room": room, "body": body})["event_id"]

    def events(self, name: str) -> List[Dict[str, Any]]:
        with self.host.lock:
            return [e for e in self.host.events if e.get("peer") == self.name and e.get("event") == name]
