"""Alice's other device and Bob, for the key request cancellation measurement (``KeyCancellationReportTests``).

``setup``: Alice's phone (a vodozemac device of hers, cross-signed by an identity this script publishes for her) and
Bob's device; Bob creates ``--rooms`` encrypted rooms (one by default), invites Alice, her phone joins, and Bob sends
``--count`` messages, in turn into each room, each in a Megolm session of its own whose key nobody gets. The Mac that signs in as Alice then sees ``--count`` unreadable
messages and asks her phone for their keys. ``deliver``: Bob opens an Olm session to the Mac and sends it every key at
once, as a late share or a restore makes them arrive together, so every request the Mac sent is answered from elsewhere
in one go and owes its cancellation.

    python late_keys_peer.py setup --homeserver URL --alice @a:x --alice-password P --bob @b:x --bob-password Q [--count N]
        [--rooms R] --state s.json
    python late_keys_peer.py deliver --homeserver URL --state s.json
"""

import argparse
import asyncio
import base64
import json
import os
import sys
import uuid

import aiohttp
import vodozemac

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from seed_company_room import Server, cross_sign, upload_device_keys_with  # noqa: E402

PICKLE_KEY = b"late-keys-peer-pickle-key-32byte"


def unpadded(data):
    return base64.b64encode(data).decode().rstrip("=")


async def setup(arguments):
    async with aiohttp.ClientSession(connector=aiohttp.TCPConnector(limit=0)) as session:
        server = Server(session, arguments.homeserver, 8)
        phone_login = await server.login(arguments.alice, arguments.alice_password, "alice's phone")
        phone = vodozemac.Account()
        phone_keys = await upload_device_keys_with(server, arguments.alice, phone_login["device_id"], phone_login["access_token"], phone)
        alice = {"user_id": arguments.alice, "password": arguments.alice_password,
                 "devices": [{"device_id": phone_login["device_id"], "access_token": phone_login["access_token"], "keys": phone_keys,
                              "signer": phone}]}
        await cross_sign(server, alice, alice["devices"])
        bob_login = await server.login(arguments.bob, arguments.bob_password, "bob's laptop")
        bob = vodozemac.Account()
        await upload_device_keys_with(server, arguments.bob, bob_login["device_id"], bob_login["access_token"], bob)
        token = bob_login["access_token"]
        rooms = []
        for number in range(arguments.rooms):
            _, created = await server.call("POST", "/_matrix/client/v3/createRoom", token=token, body={
                "preset": "private_chat", "name": f"Late keys {number + 1}", "invite": [arguments.alice],
                "initial_state": [{"type": "m.room.encryption", "state_key": "", "content": {"algorithm": "m.megolm.v1.aes-sha2"}}]})
            rooms.append(created["room_id"])
            await server.call("POST", f"/_matrix/client/v3/join/{created['room_id']}", token=phone_login["access_token"], body={})
        sessions = []
        for index in range(arguments.count):
            room = rooms[index % len(rooms)]
            group = vodozemac.GroupSession()
            key = group.session_key.to_base64()
            payload = {"type": "m.room.message", "content": {"msgtype": "m.text", "body": f"late {index}"}, "room_id": room}
            ciphertext = group.encrypt(json.dumps(payload).encode()).to_base64()
            await server.call("PUT", f"/_matrix/client/v3/rooms/{room}/send/m.room.encrypted/late-{index}", token=token, body={
                "algorithm": "m.megolm.v1.aes-sha2", "sender_key": bob.curve25519_key.to_base64(), "ciphertext": ciphertext,
                "session_id": group.session_id, "device_id": bob_login["device_id"]})
            sessions.append({"session_id": group.session_id, "session_key": key, "room": room})
        state = {"room": rooms[0], "rooms": rooms, "alice": arguments.alice, "phone": phone_login["device_id"], "bob": arguments.bob,
                 "bob_device": bob_login["device_id"], "bob_token": token, "bob_account": bob.pickle(PICKLE_KEY), "sessions": sessions}
        with open(arguments.state, "w", encoding="utf-8") as handle:
            json.dump(state, handle)
    sys.stderr.write(f"late-keys: {arguments.count} unreadable messages from bob in {len(rooms)} rooms\n")


async def deliver(arguments):
    with open(arguments.state, encoding="utf-8") as handle:
        state = json.load(handle)
    bob = vodozemac.Account.from_pickle(state["bob_account"], PICKLE_KEY)
    async with aiohttp.ClientSession(connector=aiohttp.TCPConnector(limit=0)) as session:
        server = Server(session, arguments.homeserver, 8)
        token = state["bob_token"]
        _, queried = await server.call("POST", "/_matrix/client/v3/keys/query", token=token, body={"device_keys": {state["alice"]: []}})
        macs = {device: keys for device, keys in queried["device_keys"].get(state["alice"], {}).items() if device != state["phone"]}
        if len(macs) != 1:
            raise SystemExit(f"expected one device of alice besides her phone, found {sorted(macs)}")
        mac, keys = next(iter(macs.items()))
        curve = keys["keys"][f"curve25519:{mac}"]
        ed = keys["keys"][f"ed25519:{mac}"]
        _, claimed = await server.call("POST", "/_matrix/client/v3/keys/claim", token=token,
                                       body={"one_time_keys": {state["alice"]: {mac: "signed_curve25519"}}})
        one_time = next(iter(claimed["one_time_keys"][state["alice"]][mac].values()))["key"]
        olm = bob.create_outbound_session(vodozemac.Curve25519PublicKey.from_base64(curve), vodozemac.Curve25519PublicKey.from_base64(one_time))
        for entry in state["sessions"]:
            payload = {"type": "m.room_key", "sender": state["bob"], "sender_device": state["bob_device"],
                       "keys": {"ed25519": bob.ed25519_key.to_base64()}, "recipient": state["alice"], "recipient_keys": {"ed25519": ed},
                       "content": {"algorithm": "m.megolm.v1.aes-sha2", "room_id": entry["room"], "session_id": entry["session_id"],
                                   "session_key": entry["session_key"]}}
            kind, body = olm.encrypt(json.dumps(payload).encode()).to_parts()
            content = {"algorithm": "m.olm.v1.curve25519-aes-sha2", "sender_key": bob.curve25519_key.to_base64(),
                       "ciphertext": {curve: {"type": kind, "body": unpadded(body)}}}
            await server.call("PUT", f"/_matrix/client/v3/sendToDevice/m.room.encrypted/{uuid.uuid4().hex}", token=token,
                              body={"messages": {state["alice"]: {mac: content}}})
    sys.stderr.write(f"late-keys: {len(state['sessions'])} keys sent to alice's {mac}\n")


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    first = commands.add_parser("setup")
    first.add_argument("--homeserver", required=True)
    first.add_argument("--alice", required=True)
    first.add_argument("--alice-password", required=True)
    first.add_argument("--bob", required=True)
    first.add_argument("--bob-password", required=True)
    first.add_argument("--count", type=int, default=60)
    first.add_argument("--rooms", type=int, default=1)
    first.add_argument("--state", required=True)
    second = commands.add_parser("deliver")
    second.add_argument("--homeserver", required=True)
    second.add_argument("--state", required=True)
    arguments = parser.parse_args()
    asyncio.run(setup(arguments) if arguments.command == "setup" else deliver(arguments))


if __name__ == "__main__":
    main()
