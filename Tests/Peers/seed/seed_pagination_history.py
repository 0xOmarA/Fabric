"""Seeds tuwunel with the room histories of the pagination contract tests (DC 7.4, 7.5, 8.5, 8.8; run-17
I-PAGINATION-REPAIR) through the raw client-server API, and writes a manifest of what it made.

Run once per machine by the harness (``Sources/FabricTestHarness/Seeded/PaginationHistory.swift``) against a fresh server
started from the plain template; the harness then stops the server and caches its database as
``.tools/templates/pagination-history-<SHA-256 of this file>/``, which every run clones. Changing this file changes the
hash and so builds a new template. The contract tests only read these rooms, so every test of a run shares one server
started from the clone and acts as the same Alice.

What it makes:

* Three users registered with the server's registration token (two-step UIA, ``m.login.registration_token``): ``alice``,
  the account under test, who creates every room; ``bob``, who writes the history; ``carol``, who joins and leaves.
* ``permalink``: Bob's 80 messages ``permalink 0`` to ``permalink 79``.
* ``history`` (C23): 100 rounds of five events (Alice renames the room, changes its topic and Bob's power level, Bob
  writes ``history <n>``, Carol joins on even rounds and leaves on odd ones; the room's join rule is public), then the
  final name ``Lounge``, the final topic and power levels, and Bob's ``live end``, so every state event of the rounds is
  superseded.
* ``threads``: Bob's 51 threads, each a root ``root <n>`` and one reply ``reply <n>`` in its thread, then Bob's ``after
  the threads``, so a timeline of one event places none of them.
* ``replies``: Bob's 10 messages ``target <n>``, then 10 replies ``reply`` to them in order.

Every room is created by Alice as a private chat with Bob invited, and Bob joins it. The rooms are created one after
another, each with its name in its creation content: under room version 12 a room's ID is the hash of its create event,
so two creations of the same content in the same millisecond would be one room. The events of one room are sent one
after another, so their server order is the order listed; the rooms are written side by side.

    python seed_pagination_history.py --homeserver http://127.0.0.1:8008 --registration-token TOKEN --manifest out.json

The manifest is JSON::

    {"users": {"alice": USER, "bob": USER, "carol": USER},
     "permalink": {"room": ID, "events": [80 IDs]},
     "history": {"room": ID, "state_events": [400 IDs in send order], "live_end": ID},
     "threads": {"room": ID, "threads": [{"root": ID, "reply": ID}, ... 51], "after": ID},
     "replies": {"room": ID, "targets": [10 IDs], "replies": [10 IDs]}}

where USER is ``{"user_id", "device_id", "access_token", "password"}``. Exit status 0 on success, 1 when a request is
refused (the message names it). Nothing here waits on time: the template's rate limits are high, so a refusal is a
failure, not a reason to retry.
"""

import argparse
import asyncio
import json
import secrets
import sys
import uuid
from urllib.parse import quote

import aiohttp


class SeedError(Exception):
    """A request was refused."""


class Server:
    """The raw client-server API of one homeserver."""

    def __init__(self, session, base):
        self.session = session
        self.base = base.rstrip("/")

    async def call(self, method, path, token=None, body=None, accept=(200,)):
        headers = {"Authorization": f"Bearer {token}"} if token else {}
        async with self.session.request(method, self.base + path, json=body, headers=headers) as response:
            text = await response.text()
            if response.status not in accept:
                raise SeedError(f"{method} {path} answered {response.status}: {text[:300]}")
            return response.status, (json.loads(text) if text else {})

    async def register(self, localpart, registration_token):
        password = "pw-" + secrets.token_hex(12)
        body = {"username": localpart, "password": password, "inhibit_login": False}
        status, first = await self.call("POST", "/_matrix/client/v3/register", body=body, accept=(200, 401))
        if status != 200:
            body["auth"] = {"type": "m.login.registration_token", "token": registration_token, "session": first["session"]}
            _, first = await self.call("POST", "/_matrix/client/v3/register", body=body)
        return {"user_id": first["user_id"], "device_id": first["device_id"], "access_token": first["access_token"], "password": password}

    async def send(self, user, room, content, event_type="m.room.message"):
        path = f"/_matrix/client/v3/rooms/{quote(room)}/send/{event_type}/{uuid.uuid4().hex}"
        _, answer = await self.call("PUT", path, token=user["access_token"], body=content)
        return answer["event_id"]

    async def text(self, user, room, body):
        return await self.send(user, room, {"msgtype": "m.text", "body": body})

    async def state(self, user, room, event_type, content):
        _, answer = await self.call("PUT", f"/_matrix/client/v3/rooms/{quote(room)}/state/{event_type}/", token=user["access_token"], body=content)
        return answer["event_id"]

    async def shared_room(self, alice, bob, name):
        body = {"preset": "private_chat", "name": name, "invite": [bob["user_id"]], "creation_content": {"app.fabric.seed": name}}
        _, answer = await self.call("POST", "/_matrix/client/v3/createRoom", token=alice["access_token"], body=body)
        room = answer["room_id"]
        await self.call("POST", f"/_matrix/client/v3/join/{quote(room)}", token=bob["access_token"], body={})
        return room

    async def member_event(self, reader, room, user):
        path = f"/_matrix/client/v3/rooms/{quote(room)}/state/m.room.member/{quote(user['user_id'])}?format=event"
        _, answer = await self.call("GET", path, token=reader["access_token"])
        return answer["event_id"]


async def permalink(server, room, bob):
    events = [await server.text(bob, room, f"permalink {index}") for index in range(80)]
    return {"room": room, "events": events}


def power_levels(bob, level):
    """Power levels giving Bob ``level``; Alice keeps her rights as the room's creator, whom room version 12 does not
    allow in ``users``."""
    return {"users": {bob["user_id"]: level}}


async def history(server, room, alice, bob, carol, rounds=100):
    await server.state(alice, room, "m.room.join_rules", {"join_rule": "public"})
    state = []
    for index in range(rounds):
        state.append(await server.state(alice, room, "m.room.name", {"name": f"name {index}"}))
        state.append(await server.state(alice, room, "m.room.topic", {"topic": f"topic {index}"}))
        state.append(await server.state(alice, room, "m.room.power_levels", power_levels(bob, index % 50)))
        await server.text(bob, room, f"history {index}")
        if index % 2 == 0:
            await server.call("POST", f"/_matrix/client/v3/join/{quote(room)}", token=carol["access_token"], body={})
        else:
            await server.call("POST", f"/_matrix/client/v3/rooms/{quote(room)}/leave", token=carol["access_token"], body={})
        state.append(await server.member_event(alice, room, carol))
    await server.state(alice, room, "m.room.name", {"name": "Lounge"})
    await server.state(alice, room, "m.room.topic", {"topic": "The final topic"})
    await server.state(alice, room, "m.room.power_levels", power_levels(bob, 75))
    if rounds % 2 == 1:
        await server.call("POST", f"/_matrix/client/v3/join/{quote(room)}", token=carol["access_token"], body={})
    live_end = await server.text(bob, room, "live end")
    return {"room": room, "state_events": state, "live_end": live_end}


async def threads(server, room, bob, count=51):
    started = []
    for index in range(count):
        root = await server.text(bob, room, f"root {index}")
        reply = await server.send(bob, room, {
            "msgtype": "m.text", "body": f"reply {index}",
            "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}},
        })
        started.append({"root": root, "reply": reply})
    after = await server.text(bob, room, "after the threads")
    return {"room": room, "threads": started, "after": after}


async def replies(server, room, bob, count=10):
    targets = [await server.text(bob, room, f"target {index}") for index in range(count)]
    answers = []
    for target in targets:
        answers.append(await server.send(bob, room, {"msgtype": "m.text", "body": "reply", "m.relates_to": {"m.in_reply_to": {"event_id": target}}}))
    return {"room": room, "targets": targets, "replies": answers}


async def seed(arguments):
    timeout = aiohttp.ClientTimeout(total=None, sock_read=300)
    async with aiohttp.ClientSession(timeout=timeout, connector=aiohttp.TCPConnector(limit=0)) as session:
        server = Server(session, arguments.homeserver)
        alice, bob, carol = await asyncio.gather(*(server.register(name, arguments.registration_token) for name in ("alice", "bob", "carol")))
        rooms = [await server.shared_room(alice, bob, name) for name in ("permalink", "history", "threads", "replies")]
        if len(set(rooms)) != len(rooms):
            raise SeedError(f"two creations made one room: {rooms}")
        log("writing four rooms")
        made = await asyncio.gather(
            permalink(server, rooms[0], bob), history(server, rooms[1], alice, bob, carol), threads(server, rooms[2], bob), replies(server, rooms[3], bob))
        manifest = {
            "users": {"alice": alice, "bob": bob, "carol": carol},
            "permalink": made[0], "history": made[1], "threads": made[2], "replies": made[3],
        }
        with open(arguments.manifest, "w", encoding="utf-8") as handle:
            json.dump(manifest, handle)
        log("seeded the pagination history")


def log(message):
    sys.stderr.write(f"seed: {message}\n")
    sys.stderr.flush()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--homeserver", required=True)
    parser.add_argument("--registration-token", required=True)
    parser.add_argument("--manifest", required=True)
    arguments = parser.parse_args()
    try:
        asyncio.run(seed(arguments))
    except SeedError as error:
        log(f"failed: {error}")
        sys.exit(1)


if __name__ == "__main__":
    main()
