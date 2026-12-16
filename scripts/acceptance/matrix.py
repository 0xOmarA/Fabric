"""A small Matrix client-server API client over urllib: the acceptance runner's independent view of the server."""

from __future__ import annotations

import json
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from typing import Any, Dict, List, Optional, Tuple


class MatrixError(Exception):
    """A request the server refused or never answered."""

    def __init__(self, method: str, path: str, status: int, body: str):
        super().__init__(f"{method} {path} -> {status}: {body[:300]}")
        self.status = status
        self.body = body


def request(base: str, method: str, path: str, token: Optional[str] = None, body: Optional[dict] = None,
            timeout: float = 30.0) -> Dict[str, Any]:
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + path, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    if token:
        req.add_header("Authorization", "Bearer " + token)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            raw = response.read().decode() or "{}"
            return json.loads(raw)
    except urllib.error.HTTPError as error:
        raise MatrixError(method, path, error.code, error.read().decode(errors="replace")) from None


def quote(text: str) -> str:
    return urllib.parse.quote(text, safe="")


class User:
    """One account on the server, signed in on one device of its own."""

    def __init__(self, base: str, user_id: str, password: str, token: str, device_id: str):
        self.base = base
        self.user_id = user_id
        self.password = password
        self.token = token
        self.device_id = device_id
        self.localpart = user_id[1:].split(":")[0]

    def call(self, method: str, path: str, body: Optional[dict] = None) -> Dict[str, Any]:
        return request(self.base, method, path, self.token, body)

    def whoami(self) -> Dict[str, Any]:
        return self.call("GET", "/_matrix/client/v3/account/whoami")

    def display_name(self) -> str:
        """The name shown on an invitation, falling back to the localpart without a profile."""
        try:
            profile = self.call("GET", f"/_matrix/client/v3/profile/{quote(self.user_id)}/displayname")
        except MatrixError:
            return self.localpart
        return profile.get("displayname") or self.localpart

    def devices(self) -> List[Dict[str, Any]]:
        return self.call("GET", "/_matrix/client/v3/devices").get("devices", [])

    def create_room(self, name: str, invite: Optional[List[str]] = None, direct: bool = False,
                    encrypted: bool = False, preset: str = "private_chat") -> str:
        body: Dict[str, Any] = {"name": name, "preset": preset, "invite": invite or [], "is_direct": direct}
        if encrypted:
            body["initial_state"] = [{"type": "m.room.encryption", "state_key": "",
                                      "content": {"algorithm": "m.megolm.v1.aes-sha2"}}]
        return self.call("POST", "/_matrix/client/v3/createRoom", body)["room_id"]

    def invite(self, room: str, user_id: str) -> None:
        self.call("POST", f"/_matrix/client/v3/rooms/{quote(room)}/invite", {"user_id": user_id})

    def join(self, room: str) -> None:
        self.call("POST", f"/_matrix/client/v3/join/{quote(room)}", {})

    def send_text(self, room: str, text: str) -> str:
        txn = uuid.uuid4().hex
        return self.call("PUT", f"/_matrix/client/v3/rooms/{quote(room)}/send/m.room.message/{txn}",
                         {"msgtype": "m.text", "body": text})["event_id"]

    def messages(self, room: str, limit: int = 50) -> List[Dict[str, Any]]:
        """The room's newest `limit` events, newest first."""
        return self.call("GET", f"/_matrix/client/v3/rooms/{quote(room)}/messages?dir=b&limit={limit}").get("chunk", [])

    def history(self, room: str, page: int = 100, most: int = 5000, *, pages: Optional[int] = None) -> List[Dict[str, Any]]:
        """Every event of the room the server serves this user, oldest first, paged back to the room's beginning (its
        m.room.create) or the requested event or page limit."""
        events: List[Dict[str, Any]] = []
        token = ""
        while len(events) < most and pages != 0:
            if pages is not None:
                pages -= 1
            answer = self.call("GET", f"/_matrix/client/v3/rooms/{quote(room)}/messages?dir=b&limit={page}"
                                      + (f"&from={quote(token)}" if token else ""))
            chunk = answer.get("chunk", [])
            events.extend(chunk)
            token = answer.get("end", "")
            if not chunk or not token:
                break
        return list(reversed(events))

    def events_from(self, room: str, sender: str) -> List[Dict[str, Any]]:
        """The sender's non-state events in up to ten pages, oldest first."""
        return [e for e in self.history(room, pages=10) if e.get("sender") == sender and "state_key" not in e]

    def text_absent(self, room: str, text: str, sender: str = "") -> Tuple[bool, str]:
        """Whether no event of the room holds `text` (from `sender` when given), with why: a read that did not reach
        the room's beginning, or a room with encrypted events this user cannot read, proves no absence and answers
        False. For a row's check that a message is not in a room."""
        events = self.history(room)
        if not any(e.get("type") == "m.room.create" for e in events):
            return False, f"the read of {room} did not reach the room's beginning ({len(events)} events)"
        sealed = [e for e in events if e.get("type") == "m.room.encrypted" and (not sender or e.get("sender") == sender)]
        if sealed:
            return False, f"{room} holds {len(sealed)} encrypted event(s) this read cannot open"
        hits = [e.get("event_id") for e in events if (not sender or e.get("sender") == sender) and text in json.dumps(e)]
        return (not hits), (f"{room} holds it in {hits}" if hits else f"none of the {len(events)} events of {room} holds it")

    def texts(self, room: str, limit: int = 50) -> List[Dict[str, Any]]:
        """The room's newest text messages, newest first, as {sender, body, event_id}."""
        found = []
        for event in self.messages(room, limit):
            if event.get("type") == "m.room.message":
                found.append({"sender": event.get("sender"), "body": event.get("content", {}).get("body"),
                              "event_id": event.get("event_id")})
        return found

    def joined_members(self, room: str) -> List[str]:
        return list(self.call("GET", f"/_matrix/client/v3/rooms/{quote(room)}/joined_members").get("joined", {}).keys())

    def membership(self, room: str, user_id: str) -> Optional[str]:
        """`user_id`'s membership in `room` as this user reads its member event; `None` when it reads none. A user who
        is not in the room reads none: tuwunel answers 404, Synapse refuses the read of the room's state with 403
        M_FORBIDDEN ("not in room")."""
        try:
            state = self.call("GET", f"/_matrix/client/v3/rooms/{quote(room)}/state/m.room.member/{quote(user_id)}")
        except MatrixError as error:
            if error.status == 404 or (error.status == 403 and '"M_FORBIDDEN"' in error.body and "not in room" in error.body):
                return None
            raise
        return state.get("membership")


def register(base: str, localpart: str, password: str, token: str, device: str = "ACCEPTANCE") -> User:
    """Registers `localpart` through user-interactive auth with the registration token, signed in on `device`."""
    body: Dict[str, Any] = {"username": localpart, "password": password, "device_id": device,
                            "initial_device_display_name": "acceptance runner", "inhibit_login": False}
    session = None
    for _ in range(4):
        try:
            answer = request(base, "POST", "/_matrix/client/v3/register", None, body)
            return User(base, answer["user_id"], password, answer["access_token"], answer["device_id"])
        except MatrixError as error:
            if error.status != 401:
                raise
            flows = json.loads(error.body)
            session = flows.get("session", session)
            done = set(flows.get("completed", []))
            stages = next((flow["stages"] for flow in flows.get("flows", [])), [])
            stage = next((s for s in stages if s not in done), None)
            if stage is None:
                raise
            auth: Dict[str, Any] = {"type": stage, "session": session}
            if stage == "m.login.registration_token":
                auth["token"] = token
            body["auth"] = auth
    raise MatrixError("POST", "/_matrix/client/v3/register", 0, "user-interactive auth did not finish")


def register_shared_secret(base: str, localpart: str, password: str, secret: str, admin: bool = False) -> User:
    """Registers `localpart` through Synapse's shared secret (`/_synapse/admin/v1/register`): a nonce, then the user with
    the hex HMAC-SHA1 of `nonce NUL localpart NUL password NUL admin|notadmin` under the secret. No UIA, no rate limit."""
    import hashlib
    import hmac
    nonce = request(base, "GET", "/_synapse/admin/v1/register")["nonce"]
    role = "admin" if admin else "notadmin"
    mac = hmac.new(secret.encode(), "\x00".join([nonce, localpart, password, role]).encode(), hashlib.sha1).hexdigest()
    answer = request(base, "POST", "/_synapse/admin/v1/register",
                     body={"nonce": nonce, "username": localpart, "password": password, "admin": admin, "mac": mac})
    return User(base, answer["user_id"], password, answer["access_token"], answer["device_id"])


def login(base: str, user: str, password: str, device: str) -> User:
    answer = request(base, "POST", "/_matrix/client/v3/login",
                     body={"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user},
                           "password": password, "device_id": device})
    return User(base, answer["user_id"], password, answer["access_token"], answer["device_id"])


def wait_until_up(base: str, timeout: float) -> None:
    deadline = time.monotonic() + timeout
    last: Optional[Exception] = None
    while time.monotonic() < deadline:
        try:
            request(base, "GET", "/_matrix/client/versions", timeout=2)
            return
        except Exception as error:  # noqa: BLE001 - any failure means not up yet
            last = error
            time.sleep(0.2)
    raise TimeoutError(f"{base} did not answer within {timeout} s: {last}")
