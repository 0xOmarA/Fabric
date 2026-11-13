"""The large account of acceptance rows I1 to I3, made over the client-server API: its shape and `fill`.

Shared by the rows (scripts/acceptance/rows_i1_i3.py, which caches the filled server) and the test harness's seed script
(Tests/Peers/seed/seed_rows_i_account.py, which seeds tuwunel or Synapse with the same account). It needs only the
standard library and `matrix`, so a program that imports it pulls in nothing of the acceptance runner.

    filled = large_account.fill("http://127.0.0.1:8008", registration_token)
"""

from __future__ import annotations

import json
import random
import time
import urllib.error
import uuid
from concurrent.futures import ThreadPoolExecutor
from typing import Any, Callable, Dict, Iterable, List, Optional, Tuple

import matrix

FILL_VERSION = 1
SHAPE = {
    "members": 60,            # users besides main and peer
    "small_rooms": 300,       # unencrypted rooms of main and two members
    "encrypted_rooms": 60,    # encrypted rooms of main and `encrypted_members` members
    "encrypted_members": 20,
    "direct_rooms": 20,       # direct chats of main and peer
    "spaces": 4,              # spaces of main; each lists `space_children` small rooms, the first also the last space
    "space_children": 12,
    "big_messages": 10_000,   # messages in the one big room
    "big_members": 40,
}
PREFIX = "LA"                 # every room name starts with it, so the window's rows of the account are found by name
BIG_ROOM = f"{PREFIX} ten thousand messages"
PARALLEL = 16


def call(base: str, method: str, path: str, token: Optional[str] = None, body: Optional[dict] = None) -> Dict[str, Any]:
    """One request, retried on 429, 5xx and refused connections (tuwunel under a fully busy machine)."""
    last: Optional[Exception] = None
    for attempt in range(8):
        try:
            return matrix.request(base, method, path, token, body, timeout=120)
        except matrix.MatrixError as error:
            last = error
            if error.status == 429:
                try:
                    time.sleep(json.loads(error.body).get("retry_after_ms", 500) / 1000)
                except ValueError:
                    time.sleep(0.5)
                continue
            if error.status < 500:
                raise
        except (urllib.error.URLError, OSError) as error:
            last = error
        time.sleep(0.2 * (attempt + 1))
    raise RuntimeError(f"{method} {path} failed after retries: {last}")


def each(work: Iterable[Callable[[], Any]], workers: int = PARALLEL) -> List[Any]:
    with ThreadPoolExecutor(max_workers=workers) as pool:
        return [f.result() for f in [pool.submit(w) for w in work]]


def message_content(n: int) -> Dict[str, Any]:
    """Message `n` of the big room: mixed lengths and kinds, each body starting with its five-digit number."""
    number = f"{n:05d}"
    if n % 13 == 0:
        return {"msgtype": "m.text", "body": f"{number} formatted: bold, a link and code",
                "format": "org.matrix.custom.html",
                "formatted_body": f"{number} formatted: <b>bold</b>, <a href=\"https://example.org/{n}\">a link</a> "
                                  f"and <code>code()</code>"}
    if n % 17 == 0:
        return {"msgtype": "m.emote", "body": f"{number} waves at the room"}
    if n % 11 == 0:
        return {"msgtype": "m.text", "body": f"{number} three lines\nthe second line of {n}\nand the third"}
    if n % 7 == 0:
        sentence = f"This is a longer message, number {n}, that wraps over several lines in the transcript. "
        return {"msgtype": "m.text", "body": number + " " + sentence * 5}
    return {"msgtype": "m.text", "body": f"{number} short message"}


def fill(base: str, token: str, log: Callable[[str], None] = print) -> Dict[str, Any]:
    """Fills an empty server at `base` with the large account, registering with the server's `token`; returns its
    manifest."""
    started = time.monotonic()

    def register(localpart: str) -> Dict[str, str]:
        user = matrix.register(base, localpart, "pw-" + uuid.uuid4().hex[:16], token)
        return {"user_id": user.user_id, "password": user.password, "token": user.token, "device_id": user.device_id}

    names = ["main", "peer"] + [f"member{i:03d}" for i in range(SHAPE["members"])]
    log(f"registering {len(names)} users")
    users = each([lambda n=n: register(n) for n in names])
    main, peer, members = users[0], users[1], users[2:]

    def create(creator: Dict[str, str], body: Dict[str, Any]) -> str:
        return call(base, "POST", "/_matrix/client/v3/createRoom", creator["token"], body)["room_id"]

    def public(name: str, encrypted: bool = False, space: bool = False) -> Dict[str, Any]:
        body: Dict[str, Any] = {"preset": "public_chat", "name": name, "visibility": "private"}
        if encrypted:
            body["initial_state"] = [{"type": "m.room.encryption", "state_key": "",
                                      "content": {"algorithm": "m.megolm.v1.aes-sha2"}}]
        if space:
            body["creation_content"] = {"type": "m.space"}
        return body

    # tuwunel refuses a user's concurrent room creations, so each creator creates its rooms one after another and the
    # creators run in parallel.
    plan: List[Tuple[str, int, Dict[str, str], Dict[str, Any]]] = []
    for i in range(SHAPE["small_rooms"]):
        plan.append(("small", i, members[i % len(members)], public(f"{PREFIX} small {i:03d}")))
    for i in range(SHAPE["encrypted_rooms"]):
        plan.append(("encrypted", i, members[(i * 7) % len(members)], public(f"{PREFIX} encrypted {i:03d}", True)))
    for i in range(SHAPE["direct_rooms"]):
        plan.append(("direct", i, peer, {"preset": "private_chat", "is_direct": True, "invite": [main["user_id"]],
                                          "visibility": "private"}))
    for i in range(SHAPE["spaces"]):
        plan.append(("space", i, main, public(f"{PREFIX} space {i}", space=True)))
    plan.append(("big", 0, peer, public(BIG_ROOM)))
    by_creator: Dict[str, List[Tuple[str, int, Dict[str, str], Dict[str, Any]]]] = {}
    for item in plan:
        by_creator.setdefault(item[2]["user_id"], []).append(item)
    log(f"creating {len(plan)} rooms with {len(by_creator)} creators")
    rooms: Dict[str, Dict[int, str]] = {"small": {}, "encrypted": {}, "direct": {}, "space": {}, "big": {}}

    def create_all(items: List[Tuple[str, int, Dict[str, str], Dict[str, Any]]]) -> None:
        for kind, index, creator, body in items:
            rooms[kind][index] = create(creator, body)

    each([lambda items=items: create_all(items) for items in by_creator.values()])
    small = [rooms["small"][i] for i in range(SHAPE["small_rooms"])]
    encrypted = [rooms["encrypted"][i] for i in range(SHAPE["encrypted_rooms"])]
    direct = [rooms["direct"][i] for i in range(SHAPE["direct_rooms"])]
    spaces = [rooms["space"][i] for i in range(SHAPE["spaces"])]
    big = rooms["big"][0]

    def join(user: Dict[str, str], room: str) -> None:
        call(base, "POST", f"/_matrix/client/v3/join/{matrix.quote(room)}", user["token"], {})

    small_members = [[members[(2 * i + 1) % len(members)]] for i in range(len(small))]
    encrypted_members = [[members[(i + k) % len(members)] for k in range(1, SHAPE["encrypted_members"])]
                         for i in range(len(encrypted))]
    joins = [(main, r) for r in small + encrypted + direct + [big]]
    joins += [(m, r) for r, ms in zip(small, small_members) for m in ms]
    joins += [(m, r) for r, ms in zip(encrypted, encrypted_members) for m in ms]
    joins += [(m, big) for m in members[:SHAPE["big_members"]]]
    log(f"{len(joins)} joins")
    each([lambda u=u, r=r: join(u, r) for u, r in joins])
    call(base, "PUT", f"/_matrix/client/v3/user/{matrix.quote(main['user_id'])}/account_data/m.direct", main["token"],
         {peer["user_id"]: direct})

    log("spaces and their children")
    children = []
    for s, space in enumerate(spaces):
        listed = small[s * SHAPE["space_children"]:(s + 1) * SHAPE["space_children"]]
        if s == 0 and len(spaces) > 1:
            listed = listed + [spaces[-1]]
        children += [(space, child) for child in listed]
    each([lambda s=s, c=c: call(base, "PUT", f"/_matrix/client/v3/rooms/{matrix.quote(s)}/state/m.space.child/"
                                f"{matrix.quote(c)}", main["token"], {"via": ["localhost"]}) for s, c in children])

    def send(user: Dict[str, str], room: str, content: Dict[str, Any], kind: str = "m.room.message") -> str:
        return call(base, "PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/{kind}/{uuid.uuid4().hex}",
                    user["token"], content)["event_id"]

    log(f"sending {SHAPE['big_messages']} messages to the big room")
    senders = [peer, main] + members[:SHAPE["big_members"]]
    big_events: Dict[int, str] = {}
    lanes = PARALLEL

    def lane(k: int) -> None:
        for n in range(1 + k, SHAPE["big_messages"] + 1, lanes):
            big_events[n] = send(senders[n % len(senders)], big, message_content(n))

    each([lambda k=k: lane(k) for k in range(lanes)], workers=lanes)

    log("one recent message per room")
    recent: Dict[str, Tuple[Dict[str, str], str]] = {}

    def recent_text(user: Dict[str, str], room: str, n: int) -> None:
        recent[room] = (user, send(user, room, {"msgtype": "m.text", "body": f"recent message {n}"}))

    def recent_encrypted(user: Dict[str, str], room: str) -> None:
        content = {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": uuid.uuid4().hex * 4,
                   "session_id": uuid.uuid4().hex, "sender_key": uuid.uuid4().hex, "device_id": user["device_id"]}
        recent[room] = (user, send(user, room, content, "m.room.encrypted"))

    work: List[Callable[[], Any]] = []
    work += [lambda r=r, ms=ms, n=n: recent_text(ms[0], r, n) for n, (r, ms) in enumerate(zip(small, small_members))]
    work += [lambda r=r: recent_text(peer, r, 0) for r in direct]
    work += [lambda r=r, ms=ms: recent_encrypted(ms[0], r) for r, ms in zip(encrypted, encrypted_members)]
    each(work)

    log("receipts")

    def receipt(user: Dict[str, str], room: str, event: str) -> None:
        call(base, "POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(event)}",
             user["token"], {})

    chooser = random.Random(7)
    receipts = [(main, room, event) for i, (room, (_, event)) in enumerate(sorted(recent.items())) if i % 2 == 0]
    receipts += [(m, big, big_events[chooser.randint(1, SHAPE["big_messages"])]) for m in members[:SHAPE["big_members"]]]
    receipts += [(main, big, big_events[SHAPE["big_messages"] - 40])]
    each([lambda u=u, r=r, e=e: receipt(u, r, e) for u, r, e in receipts])
    took = time.monotonic() - started
    log(f"filled in {took:.0f} s")
    return {"users": users, "main": 0, "peer": 1, "small_rooms": small, "encrypted_rooms": encrypted,
            "direct_rooms": direct, "spaces": spaces, "big_room": big, "big_first_event": big_events[1],
            "big_messages": SHAPE["big_messages"], "joined_rooms": len(small) + len(encrypted) + len(direct) + 1,
            "fill_seconds": round(took, 1), "shape": SHAPE, "fill_version": FILL_VERSION}
