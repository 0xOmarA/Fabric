"""The first-run account: a company-sized account whose fresh sign-in shows how conversations open before their history
is on the device. Its shape, `fill`, `burst` and a command line that caches, serves and measures it.

One account (`main`) in 150 conversations: 40 direct, 110 group conversations (30 of them encrypted), with long
histories: one plain room of 30,000 messages, one encrypted room of 20,000, one direct conversation of 12,000, six
rooms of 3,000, forty of 400 and the rest of 60. Every message body starts with `FR <room index> #<n>` (n counts from
1, the oldest), so a reader of the window knows which room and which message it shows. Encrypted rooms hold
`m.room.encrypted` events whose ciphertext no device can read (as `large_account` does); the window shows them as
rows that cannot be decrypted yet, which is enough to time when a conversation's rows appear. A last message is sent
to every room in a fixed order, so the conversation list's order is known: room index 0 is the most recent.

    python3 scripts/acceptance/first_run_account.py fill          # seed once, cached in the main .build
    python3 scripts/acceptance/first_run_account.py where         # the cache folder
    python3 scripts/acceptance/first_run_account.py serve --port 18960 --folder /private/tmp/fr-serve
                                                                  # a tuwunel on a clone of it, until Ctrl-C
    python3 scripts/acceptance/first_run_account.py burst --url http://127.0.0.1:18960 --count 120
                                                                  # 120 new messages in each of the 20 newest rooms

`fill` needs only the standard library, `matrix` and `large_account`, so the harness's seed script
(`Tests/Peers/seed/seed_first_run_account.py`) imports it unchanged and seeds tuwunel or Synapse with the same account.
The row that signs in and times each conversation is S1 in `rows_first_run.py`.
"""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import shutil
import signal
import sys
import time
import uuid
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

import matrix
from large_account import call, each

FILL_VERSION = 1
PREFIX = "FR"
SHAPE = {
    "members": 30,            # group members besides main
    "direct": 40,             # direct conversations, each with a partner of its own
    "groups": 110,            # group conversations
    "encrypted_groups": 30,   # of the groups, the encrypted ones (index 1, then every third group)
    "group_members": 6,       # members of each group besides main
}
# Messages per conversation by its kind of history, and how many conversations have it. Index 0 of the list of
# conversations is the plain 30,000 room, index 1 the encrypted 20,000 room, index 2 the 12,000 direct conversation.
HISTORY = {"huge_plain": 30_000, "huge_encrypted": 20_000, "huge_direct": 12_000, "large": 3_000, "medium": 400,
           "small": 60}
LARGE_ROOMS = 6
MEDIUM_ROOMS = 40
PARALLEL = 24


def body(room: int, n: int) -> Dict[str, Any]:
    """Message `n` of room `room`: mixed lengths, each body starting with `FR <room> #<n>`."""
    head = f"{PREFIX} {room:03d} #{n}"
    if n % 9 == 0:
        return {"msgtype": "m.text", "body": head + " " + "a longer line that wraps in the transcript. " * 4}
    if n % 5 == 0:
        return {"msgtype": "m.text", "body": f"{head} two lines\nand the second of {n}"}
    return {"msgtype": "m.text", "body": f"{head} short"}


def history_of(index: int, kind: str) -> int:
    """How many messages conversation `index` (in list order) of `kind` holds."""
    if index == 0:
        return HISTORY["huge_plain"]
    if index == 1:
        return HISTORY["huge_encrypted"]
    if index == 2:
        return HISTORY["huge_direct"]
    if index < 3 + LARGE_ROOMS:
        return HISTORY["large"]
    if index < 3 + LARGE_ROOMS + MEDIUM_ROOMS:
        return HISTORY["medium"]
    return HISTORY["small"]


def plan() -> List[Dict[str, Any]]:
    """The 150 conversations in list order (index 0 newest): kind, encryption and history. Direct conversations are
    spread through the list (every fourth from index 2), groups fill the rest; index 1 and every third group are
    encrypted until 30 are."""
    conversations: List[Dict[str, Any]] = []
    total = SHAPE["direct"] + SHAPE["groups"]
    direct_left, encrypted_left = SHAPE["direct"], SHAPE["encrypted_groups"]
    group_seen = 0
    for index in range(total):
        direct = direct_left > 0 and (index == 2 or (index > 2 and index % 4 == 2) or total - index <= direct_left)
        if direct and index != 1:
            direct_left -= 1
            conversations.append({"index": index, "kind": "direct", "encrypted": index % 8 == 2,
                                  "messages": history_of(index, "direct")})
            continue
        encrypted = encrypted_left > 0 and (index == 1 or group_seen % 3 == 1)
        if encrypted:
            encrypted_left -= 1
        group_seen += 1
        conversations.append({"index": index, "kind": "group", "encrypted": encrypted,
                              "messages": history_of(index, "group")})
    return conversations


def fill(base: str, token: str, log: Callable[[str], None] = print) -> Dict[str, Any]:
    """Fills an empty server at `base` with the first-run account, registering with the server's `token`; returns its
    manifest."""
    started = time.monotonic()
    conversations = plan()

    def register(localpart: str) -> Dict[str, str]:
        user = matrix.register(base, localpart, "pw-" + uuid.uuid4().hex[:16], token)
        return {"user_id": user.user_id, "password": user.password, "token": user.token, "device_id": user.device_id}

    names = ["main"] + [f"frmember{i:03d}" for i in range(SHAPE["members"])] + \
            [f"frpartner{i:03d}" for i in range(SHAPE["direct"])]
    log(f"registering {len(names)} users")
    users = each([lambda n=n: register(n) for n in names], workers=PARALLEL)
    main = users[0]
    members = users[1:1 + SHAPE["members"]]
    partners = users[1 + SHAPE["members"]:]

    def display_name(user: Dict[str, str], name: str) -> None:
        call(base, "PUT", f"/_matrix/client/v3/profile/{matrix.quote(user['user_id'])}/displayname", user["token"],
             {"displayname": name})

    each([lambda u=u, i=i: display_name(u, f"{PREFIX} Member {i:03d}") for i, u in enumerate(members)]
         + [lambda u=u, i=i: display_name(u, f"{PREFIX} Partner {i:03d}") for i, u in enumerate(partners)]
         + [lambda: display_name(main, f"{PREFIX} Main")], workers=PARALLEL)

    encryption = [{"type": "m.room.encryption", "state_key": "", "content": {"algorithm": "m.megolm.v1.aes-sha2"}}]
    partner_of: Dict[int, Dict[str, str]] = {}
    group_members: Dict[int, List[Dict[str, str]]] = {}
    plans: Dict[str, List[Tuple[int, Dict[str, Any]]]] = {}
    direct_seen = 0
    for c in conversations:
        if c["kind"] == "direct":
            partner = partners[direct_seen]
            direct_seen += 1
            partner_of[c["index"]] = partner
            room_body: Dict[str, Any] = {"preset": "trusted_private_chat", "is_direct": True,
                                         "invite": [main["user_id"]], "visibility": "private"}
            creator = partner
        else:
            group = [members[(c["index"] + k) % len(members)] for k in range(SHAPE["group_members"])]
            group_members[c["index"]] = group
            room_body = {"preset": "public_chat", "name": f"{PREFIX} room {c['index']:03d}", "visibility": "private"}
            creator = group[0]
        if c["encrypted"]:
            room_body["initial_state"] = encryption
        plans.setdefault(creator["user_id"], []).append((c["index"], room_body))
    creators = {u["user_id"]: u for u in users}
    rooms: Dict[int, str] = {}

    # tuwunel refuses a user's concurrent room creations: each creator creates its rooms in turn, creators in parallel.
    def create_all(creator: Dict[str, str], items: List[Tuple[int, Dict[str, Any]]]) -> None:
        for index, room_body in items:
            rooms[index] = call(base, "POST", "/_matrix/client/v3/createRoom", creator["token"], room_body)["room_id"]

    log(f"creating {len(conversations)} conversations")
    each([lambda c=creators[k], items=v: create_all(c, items) for k, v in plans.items()], workers=PARALLEL)

    def join(user: Dict[str, str], room: str) -> None:
        call(base, "POST", f"/_matrix/client/v3/join/{matrix.quote(room)}", user["token"], {})

    joins = [(main, rooms[c["index"]]) for c in conversations]
    joins += [(m, rooms[i]) for i, group in group_members.items() for m in group[1:]]
    log(f"{len(joins)} joins")
    each([lambda u=u, r=r: join(u, r) for u, r in joins], workers=PARALLEL)
    direct_map: Dict[str, List[str]] = {}
    for index, partner in partner_of.items():
        direct_map.setdefault(partner["user_id"], []).append(rooms[index])
    call(base, "PUT", f"/_matrix/client/v3/user/{matrix.quote(main['user_id'])}/account_data/m.direct", main["token"],
         direct_map)

    def senders_of(index: int) -> List[Dict[str, str]]:
        if index in partner_of:
            return [partner_of[index], main]
        return group_members[index] + [main]

    def send(user: Dict[str, str], room: str, content: Dict[str, Any], encrypted: bool) -> str:
        kind = "m.room.message"
        if encrypted:
            kind = "m.room.encrypted"
            content = {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": uuid.uuid4().hex * 4,
                       "session_id": "FRSESSION" + room[1:9], "sender_key": "FRKEY" + user["device_id"],
                       "device_id": user["device_id"]}
        return call(base, "PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/{kind}/{uuid.uuid4().hex}",
                    user["token"], content)["event_id"]

    # Every conversation's history but its last message, oldest first. A room's messages go out in order: lanes take
    # whole rooms, and the three huge rooms are split into ordered runs, one lane each (a run's messages are in order;
    # runs of one room interleave, so `#n` ordering within the huge rooms holds per run, not across runs).
    total = sum(c["messages"] for c in conversations)
    log(f"sending {total} messages")
    work: List[Callable[[], Any]] = []
    sent = [0]

    def run(c: Dict[str, Any], first: int, last: int) -> None:
        senders = senders_of(c["index"])
        room = rooms[c["index"]]
        for n in range(first, last + 1):
            send(senders[n % len(senders)], room, body(c["index"], n), c["encrypted"])
            sent[0] += 1
            if sent[0] % 5000 == 0:
                log(f"  {sent[0]} of {total} sent ({time.monotonic() - started:.0f} s)")

    for c in conversations:
        history = c["messages"] - 1
        runs = 1 if history < 2000 else 8
        step = (history + runs - 1) // runs
        for k in range(runs):
            first, last = 1 + k * step, min(history, (k + 1) * step)
            if first <= last:
                work.append(lambda c=c, f=first, l=last: run(c, f, l))
    # The list is in conversation order, so the huge rooms' runs start first and the small rooms fill the lanes after.
    each(work, workers=PARALLEL)

    log("one last message per conversation, oldest-listed first")
    last_events: Dict[int, str] = {}
    for c in reversed(conversations):
        senders = senders_of(c["index"])
        last_events[c["index"]] = send(senders[0], rooms[c["index"]], body(c["index"], c["messages"]), c["encrypted"])
    took = time.monotonic() - started
    log(f"filled in {took:.0f} s")
    return {
        "fill_version": FILL_VERSION, "shape": SHAPE, "history": HISTORY,
        "users": users, "main": 0,
        "conversations": [dict(c, room_id=rooms[c["index"]], last_event=last_events[c["index"]],
                               name=(f"{PREFIX} room {c['index']:03d}" if c["kind"] == "group"
                                     else f"{PREFIX} Partner {partners.index(partner_of[c['index']]):03d}"),
                               partner=partner_of[c["index"]]["user_id"] if c["kind"] == "direct" else None)
                          for c in conversations],
        "messages": total, "fill_seconds": round(took, 1),
    }


def burst(base: str, manifest: Dict[str, Any], count: int, rooms: int = 20,
          log: Callable[[str], None] = print) -> Dict[int, int]:
    """`count` new messages in each of the `rooms` newest conversations, sent by someone other than main, numbered on
    from each room's last; returns the new highest number per room index. Run while the app is quit, more than the
    sync's timeline limit, it leaves a gap between what the app holds and the new messages."""
    users = {u["user_id"]: u for u in manifest["users"]}
    main_id = manifest["users"][manifest["main"]]["user_id"]
    tops: Dict[int, int] = {}

    def one(c: Dict[str, Any]) -> None:
        sender: Optional[Dict[str, str]] = users.get(c["partner"]) if c["partner"] else None
        if sender is None:
            members = matrix.request(base, "GET", f"/_matrix/client/v3/rooms/{matrix.quote(c['room_id'])}/joined_members",
                                     users[main_id]["token"])["joined"]
            sender = next(users[u] for u in sorted(members) if u != main_id and u in users)
        top = c.get("top", c["messages"])
        for n in range(top + 1, top + count + 1):
            content = body(c["index"], n)
            kind = "m.room.message"
            if c["encrypted"]:
                kind = "m.room.encrypted"
                content = {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": uuid.uuid4().hex * 4,
                           "session_id": "FRBURST", "sender_key": "FRKEY", "device_id": sender["device_id"]}
            call(base, "PUT", f"/_matrix/client/v3/rooms/{matrix.quote(c['room_id'])}/send/{kind}/{uuid.uuid4().hex}",
                 sender["token"], content)
        tops[c["index"]] = top + count

    newest = manifest["conversations"][:rooms]
    log(f"{count} new messages in each of {len(newest)} conversations")
    each([lambda c=c: one(c) for c in newest], workers=PARALLEL)
    return tops


# MARK: The cache, the server and the command line

MAIN_BUILD = (Path(__file__).resolve().parents[2] / '.build')
CACHE_ROOT = MAIN_BUILD / "acceptance-first-run-account"


def tuwunel() -> Path:
    import kit
    return kit.TUWUNEL


def cache_key() -> str:
    """The cache's key: the fill's version and shape and the tuwunel binary. A change to what `fill` sends must raise
    `FILL_VERSION`."""
    binary = tuwunel()
    material = json.dumps([FILL_VERSION, SHAPE, HISTORY, LARGE_ROOMS, MEDIUM_ROOMS, binary.stat().st_size])
    return hashlib.sha256(material.encode()).hexdigest()[:16]


def cached(work: Path, port: int, log: Callable[[str], None] = print) -> Tuple[Path, Dict[str, Any]]:
    """The cached account: its database folder and manifest, filled first (a tuwunel on `port` in `work`) when no run
    has filled it yet. One machine-wide lock per key, so two runs never fill the same one."""
    import kit
    key = cache_key()
    cache = CACHE_ROOT / key
    CACHE_ROOT.mkdir(parents=True, exist_ok=True)
    fd = os.open(CACHE_ROOT / f"{key}.lock", os.O_RDWR | os.O_CREAT, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        if not (cache / "manifest.json").exists():
            shutil.rmtree(work, ignore_errors=True)
            server = kit.Server(work, port).start()
            try:
                manifest = fill(server.url, kit.REGISTRATION_TOKEN, log)
            finally:
                server.stop()
            manifest["db_bytes"] = sum(f.stat().st_size for f in (work / "db").rglob("*") if f.is_file())
            staging = CACHE_ROOT / f"{key}.staging"
            shutil.rmtree(staging, ignore_errors=True)
            staging.mkdir()
            kit.run(["/bin/cp", "-cR", str(work / "db"), str(staging / "db")], timeout=600)
            (staging / "manifest.json").write_text(json.dumps(manifest, indent=1))
            os.rename(staging, cache)
            shutil.rmtree(work, ignore_errors=True)
            log(f"first-run account filled in {manifest['fill_seconds']} s, database {manifest['db_bytes'] / 1e6:.0f} "
                f"MB, kept in {cache}")
    finally:
        os.close(fd)
    return cache / "db", json.loads((cache / "manifest.json").read_text())


def serve(port: int, folder: Path) -> int:
    """A tuwunel on an APFS clone of the cached account until interrupted; prints its address and manifest."""
    import kit
    db, manifest = cached(Path(f"/private/tmp/fabric-first-run-fill-{os.getpid()}"), port + 1, lambda m: print(m, flush=True))
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    kit.run(["/bin/cp", "-cR", str(db), str(folder / "db")], timeout=600)
    server = kit.Server(folder, port).start()
    (folder / "manifest.json").write_text(json.dumps(manifest, indent=1))
    main = manifest["users"][manifest["main"]]
    print(f"serving {server.url}; sign in as {main['user_id']} with password {main['password']}; "
          f"manifest {folder / 'manifest.json'}", flush=True)
    stop = [False]
    signal.signal(signal.SIGINT, lambda *_: stop.__setitem__(0, True))
    signal.signal(signal.SIGTERM, lambda *_: stop.__setitem__(0, True))
    try:
        while not stop[0] and server.process is not None and server.process.poll() is None:
            time.sleep(0.5)
    finally:
        server.stop()
    return 0


def main_cli(argv: List[str]) -> int:
    parser = argparse.ArgumentParser(description="The first-run account: fill its cache, serve a clone, add a burst.")
    parser.add_argument("command", choices=["fill", "where", "serve", "burst", "plan"])
    parser.add_argument("--port", type=int, default=18960)
    parser.add_argument("--folder", type=Path, default=Path("/private/tmp/fabric-first-run-serve"))
    parser.add_argument("--url", default="")
    parser.add_argument("--count", type=int, default=120)
    parser.add_argument("--rooms", type=int, default=20)
    args = parser.parse_args(argv)
    if args.command == "plan":
        conversations = plan()
        print(json.dumps({"conversations": len(conversations),
                          "direct": sum(c["kind"] == "direct" for c in conversations),
                          "encrypted": sum(c["encrypted"] for c in conversations),
                          "messages": sum(c["messages"] for c in conversations)}))
        return 0
    if args.command == "where":
        print(CACHE_ROOT / cache_key())
        return 0
    if args.command == "serve":
        return serve(args.port, args.folder)
    if args.command == "burst":
        manifest = json.loads((args.folder / "manifest.json").read_text())
        print(json.dumps(burst(args.url or f"http://127.0.0.1:{args.port}", manifest, args.count, args.rooms)))
        return 0
    work = Path(f"/private/tmp/fabric-first-run-fill-{os.getpid()}")
    try:
        db, manifest = cached(work, args.port, lambda m: print(m, flush=True))
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(f"{db}: {len(manifest['conversations'])} conversations, {manifest['messages']} messages, filled in "
          f"{manifest['fill_seconds']} s, {manifest['db_bytes'] / 1e6:.0f} MB")
    return 0


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    sys.exit(main_cli(sys.argv[1:]))
