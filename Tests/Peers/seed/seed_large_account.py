"""Seeds tuwunel with the large account of ES-B18 and ES-B19 (ES 1.13.1 ``seeded(.largeAccount)``) through the raw
client-server API, and writes a manifest of what it made.

Run once per machine by the harness (``Sources/FabricTestHarness/Seeded/``) against a fresh server started from the
plain template; the harness then stops the server and caches its database as ``.tools/templates/large-account-<SHA-256
of this file>/``, which every run clones. Changing this file changes the hash and so builds a new template.

What it makes (defaults):

* 300 users registered with the server's registration token (two-step UIA, ``m.login.registration_token``). User 0 is
  the account under test (``main``), user 1 the counterpart that sends the measured traffic (``peer``).
* 3,000 rooms created by ``main`` as public rooms, so members join without invites: 200 encrypted rooms (Megolm in the
  initial state) joined by all 300 users, 2,780 small unencrypted rooms joined by two other users each, and 20
  unencrypted direct rooms of ``main`` and ``peer`` alone, private chats marked direct (the measured messages and the
  call invite go there).
* One recent message per room from a member other than ``main``: plain text in unencrypted rooms, an encrypted event
  in a session nobody shares in encrypted rooms (what a new device finds there).

    python seed_large_account.py --homeserver http://127.0.0.1:8008 --registration-token TOKEN --manifest out.json

The manifest is JSON: ``{"server_name", "users": [{"user_id", "device_id", "access_token", "password"}], "main": 0,
"peer": 1, "encrypted_rooms": [...], "small_rooms": [...], "small_room_members": [[i, j], ...], "direct_rooms": [...]}``,
where ``small_room_members`` holds, for each small room in order, the indexes in ``users`` of its two other members. Exit status 0 on success, 1 when
a request fails after its retries (the message names it).
"""

import argparse
import asyncio
import base64
import json
import os
import secrets
import sys

import aiohttp

RETRIES = 5


class SeedError(Exception):
    """A request failed for good."""


class Server:
    """The raw client-server API of one homeserver."""

    def __init__(self, session, base, parallel):
        self.session = session
        self.base = base.rstrip("/")
        self.gate = asyncio.Semaphore(parallel)

    async def call(self, method, path, token=None, body=None, accept=(200,)):
        headers = {"Authorization": f"Bearer {token}"} if token else {}
        last = None
        for attempt in range(RETRIES):
            async with self.gate:
                async with self.session.request(method, self.base + path, json=body, headers=headers) as response:
                    text = await response.text()
                    if response.status in accept:
                        return response.status, (json.loads(text) if text else {})
                    last = f"{method} {path} answered {response.status}: {text[:300]}"
                    if response.status == 429:
                        retry = json.loads(text).get("retry_after_ms", 500) if text else 500
                        await asyncio.sleep(retry / 1000)
                        continue
                    if response.status < 500:
                        break
            await asyncio.sleep(0.2 * (attempt + 1))
        raise SeedError(last)

    async def register(self, localpart, password, registration_token):
        body = {"username": localpart, "password": password, "inhibit_login": False}
        status, first = await self.call("POST", "/_matrix/client/v3/register", body=body, accept=(200, 401))
        if status == 200:
            return first
        body["auth"] = {"type": "m.login.registration_token", "token": registration_token, "session": first["session"]}
        _, answer = await self.call("POST", "/_matrix/client/v3/register", body=body)
        return answer


async def seed(arguments):
    timeout = aiohttp.ClientTimeout(total=None, sock_read=300)
    async with aiohttp.ClientSession(timeout=timeout, connector=aiohttp.TCPConnector(limit=0)) as session:
        server = Server(session, arguments.homeserver, arguments.parallel)
        users = await register_users(server, arguments)
        main, peer, others = users[0], users[1], users[2:]
        encrypted = await create_rooms(server, main, arguments.encrypted_rooms, encrypted=True, label="encrypted")
        direct = await create_rooms(server, main, arguments.direct_rooms, encrypted=False, label="direct", invite=peer)
        small_count = arguments.rooms - arguments.encrypted_rooms - arguments.direct_rooms
        small = await create_rooms(server, main, small_count, encrypted=False, label="small")
        log(f"joining {len(users) - 1} users to {len(encrypted)} encrypted rooms")
        await gather(join(server, user, room) for room in encrypted for user in users[1:])
        await gather(join(server, peer, room) for room in direct)
        small_members = {}
        member_indexes = []
        for index, room in enumerate(small):
            pair = [2 + (2 * index) % len(others), 2 + (2 * index + 1) % len(others)]
            member_indexes.append(pair)
            small_members[room] = [users[pair[0]], users[pair[1]]]
        await gather(join(server, user, room) for room, members in small_members.items() for user in members)
        log("sending one recent message per room")
        await gather(recent_encrypted(server, users[1 + index % (len(users) - 1)], room, index) for index, room in enumerate(encrypted))
        await gather(recent_text(server, peer, room, index) for index, room in enumerate(direct))
        await gather(recent_text(server, small_members[room][0], room, index) for index, room in enumerate(small))
        manifest = {
            "server_name": main["user_id"].split(":", 1)[1],
            "users": users,
            "main": 0,
            "peer": 1,
            "encrypted_rooms": encrypted,
            "small_rooms": small,
            "small_room_members": member_indexes,
            "direct_rooms": direct,
        }
        with open(arguments.manifest, "w", encoding="utf-8") as handle:
            json.dump(manifest, handle)
        log(f"seeded {len(users)} users and {len(encrypted) + len(direct) + len(small)} rooms")


async def register_users(server, arguments):
    names = ["main", "peer"] + [f"member{index:03d}" for index in range(arguments.users - 2)]

    async def one(name):
        password = "pw-" + secrets.token_hex(12)
        answer = await server.register(name, password, arguments.registration_token)
        return {"user_id": answer["user_id"], "device_id": answer["device_id"], "access_token": answer["access_token"], "password": password}

    log(f"registering {len(names)} users")
    return list(await gather(one(name) for name in names))


async def create_rooms(server, creator, count, encrypted, label, invite=None):
    """Creates the rooms one after another: tuwunel refuses a user's concurrent room creations ("sender's membership
    `leave` is not `join`"), so one creator never has two in flight. Rooms are public (members join without an
    invite), except direct rooms, which are private chats marked direct with ``invite`` invited (a call never rings
    in a public room, PN 1.9)."""
    rooms = []
    log(f"creating {count} {label} rooms")
    for index in range(count):
        body = {"preset": "public_chat", "name": f"{label} {index}", "visibility": "private"}
        if invite is not None:
            body = {"preset": "private_chat", "is_direct": True, "invite": [invite["user_id"]], "visibility": "private"}
        if encrypted:
            body["initial_state"] = [{"type": "m.room.encryption", "state_key": "", "content": {"algorithm": "m.megolm.v1.aes-sha2"}}]
        _, answer = await server.call("POST", "/_matrix/client/v3/createRoom", token=creator["access_token"], body=body)
        rooms.append(answer["room_id"])
    return rooms


async def join(server, user, room):
    await server.call("POST", f"/_matrix/client/v3/join/{room}", token=user["access_token"], body={})


async def recent_text(server, sender, room, index):
    await server.call(
        "PUT", f"/_matrix/client/v3/rooms/{room}/send/m.room.message/seed-{index}", token=sender["access_token"],
        body={"msgtype": "m.text", "body": f"recent message {index}"})


async def recent_encrypted(server, sender, room, index):
    content = {
        "algorithm": "m.megolm.v1.aes-sha2",
        "ciphertext": base64.b64encode(os.urandom(120)).decode().rstrip("="),
        "session_id": base64.b64encode(os.urandom(32)).decode().rstrip("="),
        "sender_key": base64.b64encode(os.urandom(32)).decode().rstrip("="),
        "device_id": sender["device_id"],
    }
    await server.call("PUT", f"/_matrix/client/v3/rooms/{room}/send/m.room.encrypted/seed-{index}", token=sender["access_token"], body=content)


async def gather(coroutines):
    return await asyncio.gather(*coroutines)


def log(message):
    sys.stderr.write(f"seed: {message}\n")
    sys.stderr.flush()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--homeserver", required=True)
    parser.add_argument("--registration-token", required=True)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--users", type=int, default=300)
    parser.add_argument("--rooms", type=int, default=3000)
    parser.add_argument("--encrypted-rooms", type=int, default=200)
    parser.add_argument("--direct-rooms", type=int, default=20)
    parser.add_argument("--parallel", type=int, default=24)
    arguments = parser.parse_args()
    try:
        asyncio.run(seed(arguments))
    except SeedError as error:
        log(f"failed: {error}")
        sys.exit(1)


if __name__ == "__main__":
    main()
