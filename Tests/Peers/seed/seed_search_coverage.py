"""Seeds a server with the deep-history account of the search coverage measurement: an account whose conversations hold
far more history than a first sign-in downloads, in the long-tailed shape a company account has (a few busy channels,
many quiet ones, direct conversations, and encrypted channels whose keys this Mac will never get).

Run once per machine by the harness (``Sources/FabricTestHarness/Seeded/SearchCoverageAccount.swift``) against a fresh
server started from the plain template; the harness stops the server and caches its database under
``.tools/templates/search-coverage-<digest>/``, which every run clones. It reuses ``call``, ``each`` and ``matrix`` of
``scripts/acceptance/large_account.py`` (registration that answers whatever stages the server asks, retries on 429 and
5xx), which the harness names in the cache digest.

What it makes (``SHAPE``): ``main``, the account under test, a member of every room; ``peer``, its counterpart in the
direct conversations; ten colleagues who write the channels. Unencrypted channels of 3,000, 600 and 120 messages, direct
conversations of 150 messages, and encrypted channels of 500 ``m.room.encrypted`` events whose session no device holds
(a sign-in without the key backup sees exactly this). Every message body carries a token ``cov<room>x<n>`` naming its
room and its place, so a search can ask for one message by its position in the history.

    python seed_search_coverage.py --homeserver http://127.0.0.1:8008 --registration-token TOKEN --manifest out.json

The manifest has the shape ``LargeAccountManifest`` reads (``users``, ``main``, ``peer``, ``encrypted_rooms``,
``small_rooms`` with empty ``small_room_members``, ``direct_rooms``) plus ``coverage``: one entry per room with its
``kind``, its ``messages`` and its ``index`` (the number in its tokens).
"""

import argparse
import json
import os
import sys
import uuid

ACCEPTANCE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "scripts", "acceptance")
sys.path.insert(0, os.path.abspath(ACCEPTANCE))

import large_account  # noqa: E402
import matrix  # noqa: E402

SHAPE = [
    # (kind, rooms, messages per room)
    ("channel", 2, 3_000),
    ("channel", 6, 600),
    ("channel", 12, 120),
    ("direct", 10, 150),
    ("encrypted", 4, 500),
]
COLLEAGUES = 10
WORDS = ("budget review launch plan design meeting notes draft invoice release search index server client "
         "decision summary quarterly roadmap hiring offsite contract vendor migration incident outage").split()


def body(room: int, n: int) -> str:
    """Message `n` of room `room`: a few ordinary words and the token that names it."""
    words = " ".join(WORDS[(room * 7 + n * k) % len(WORDS)] for k in range(1, 4 + n % 9))
    return f"cov{room}x{n} {words}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--homeserver", required=True)
    parser.add_argument("--registration-token", required=True)
    parser.add_argument("--manifest", required=True)
    args = parser.parse_args()
    base = args.homeserver.rstrip("/")
    call, each = large_account.call, large_account.each

    def register(localpart):
        user = matrix.register(base, localpart, "pw-" + uuid.uuid4().hex[:16], args.registration_token)
        return {"user_id": user.user_id, "password": user.password, "access_token": user.token, "device_id": user.device_id}

    users = each([lambda n=n: register(n) for n in ["main", "peer"] + [f"colleague{i:02d}" for i in range(COLLEAGUES)]])
    main_user, peer, colleagues = users[0], users[1], users[2:]

    plan = []
    for kind, count, messages in SHAPE:
        for _ in range(count):
            plan.append({"kind": kind, "messages": messages, "index": len(plan)})

    def create(entry):
        if entry["kind"] == "direct":
            creator = peer
            request = {"preset": "private_chat", "is_direct": True, "invite": [main_user["user_id"]], "visibility": "private"}
        else:
            creator = colleagues[entry["index"] % COLLEAGUES]
            request = {"preset": "public_chat", "name": f"Coverage {entry['kind']} {entry['index']:02d}", "visibility": "private"}
            if entry["kind"] == "encrypted":
                request["initial_state"] = [{"type": "m.room.encryption", "state_key": "",
                                             "content": {"algorithm": "m.megolm.v1.aes-sha2"}}]
        entry["room"] = call(base, "POST", "/_matrix/client/v3/createRoom", creator["access_token"], request)["room_id"]
        entry["writers"] = [peer] if entry["kind"] == "direct" else [colleagues[(entry["index"] + k) % COLLEAGUES] for k in range(3)]

    # tuwunel refuses a user's concurrent room creations, so the rooms are created one after another.
    for entry in plan:
        create(entry)

    def join(user, room):
        call(base, "POST", f"/_matrix/client/v3/join/{matrix.quote(room)}", user["access_token"], {})

    joins = [(main_user, e["room"]) for e in plan]
    joins += [(w, e["room"]) for e in plan if e["kind"] != "direct" for w in e["writers"]
              if w["user_id"] != colleagues[e["index"] % COLLEAGUES]["user_id"]]
    each([lambda u=u, r=r: join(u, r) for u, r in joins])
    direct = [e["room"] for e in plan if e["kind"] == "direct"]
    call(base, "PUT", f"/_matrix/client/v3/user/{matrix.quote(main_user['user_id'])}/account_data/m.direct",
         main_user["access_token"], {peer["user_id"]: direct})

    def send(user, room, kind, content):
        return call(base, "PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/{kind}/{uuid.uuid4().hex}",
                    user["access_token"], content)["event_id"]

    def fill(entry):
        for n in range(entry["messages"]):
            writer = entry["writers"][n % len(entry["writers"])]
            if entry["kind"] == "encrypted":
                content = {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": uuid.uuid4().hex * 4,
                           "session_id": uuid.uuid4().hex[:22], "sender_key": uuid.uuid4().hex[:43],
                           "device_id": writer["device_id"]}
                send(writer, entry["room"], "m.room.encrypted", content)
            else:
                send(writer, entry["room"], "m.room.message", {"msgtype": "m.text", "body": body(entry["index"], n)})

    # One lane per room: a room's messages go one after another, so the server's order is the order of `n`.
    each([lambda e=e: fill(e) for e in plan], workers=len(plan))

    channels = [e["room"] for e in plan if e["kind"] == "channel"]
    manifest = {
        "users": [{k: u[k] for k in ("user_id", "device_id", "access_token", "password")} for u in users],
        "main": 0, "peer": 1,
        "encrypted_rooms": [e["room"] for e in plan if e["kind"] == "encrypted"],
        "small_rooms": channels, "small_room_members": [[] for _ in channels], "direct_rooms": direct,
        "coverage": [{"room": e["room"], "kind": e["kind"], "messages": e["messages"], "index": e["index"]} for e in plan],
    }
    with open(args.manifest, "w") as out:
        json.dump(manifest, out, indent=1)


if __name__ == "__main__":
    main()
