"""Gives the ``changing`` colleagues of a company-room manifest (``seed_company_room.py``) a new identity: new master,
self-signing and user-signing keys, uploaded with their password as the server's user-interactive authentication asks,
and their first device signed by the new self-signing key, as a person who reset their identity on a new device does.

    python reset_identities.py --homeserver http://127.0.0.1:8008 --manifest manifest.json
"""

import argparse
import asyncio
import json
import os
import sys

import aiohttp
import vodozemac

_here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, _here)
from seed_company_room import Server, signed  # noqa: E402


async def reset(arguments):
    with open(arguments.manifest, encoding="utf-8") as handle:
        manifest = json.load(handle)
    timeout = aiohttp.ClientTimeout(total=None, sock_read=300)
    async with aiohttp.ClientSession(timeout=timeout, connector=aiohttp.TCPConnector(limit=0)) as session:
        server = Server(session, arguments.homeserver, 24)
        people = [manifest["colleagues"][index] for index in manifest["groups"]["changing"]]
        await asyncio.gather(*(one(server, person) for person in people))
    sys.stderr.write(f"reset: {len(people)} identities replaced\n")


async def one(server, person):
    user_id = person["user_id"]
    device = person["devices"][0]
    token = device["access_token"]
    master, self_signing, user_signing = vodozemac.Account(), vodozemac.Account(), vodozemac.Account()
    master_public = master.ed25519_key.to_base64()

    def by_master(usage, account):
        public = account.ed25519_key.to_base64()
        return signed({"user_id": user_id, "usage": [usage], "keys": {f"ed25519:{public}": public}}, user_id, f"ed25519:{master_public}", master)

    body = {"master_key": {"user_id": user_id, "usage": ["master"], "keys": {f"ed25519:{master_public}": master_public}},
            "self_signing_key": by_master("self_signing", self_signing), "user_signing_key": by_master("user_signing", user_signing)}
    status, answer = await server.call("POST", "/_matrix/client/v3/keys/device_signing/upload", token=token, body=body, accept=(200, 401))
    if status == 401:
        body["auth"] = {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user_id},
                        "password": person["password"], "session": answer.get("session")}
        await server.call("POST", "/_matrix/client/v3/keys/device_signing/upload", token=token, body=body)
    _, queried = await server.call("POST", "/_matrix/client/v3/keys/query", token=token, body={"device_keys": {user_id: [device["device_id"]]}})
    keys = queried["device_keys"][user_id][device["device_id"]]
    self_public = self_signing.ed25519_key.to_base64()
    await server.call("POST", "/_matrix/client/v3/keys/signatures/upload", token=token,
                      body={user_id: {device["device_id"]: signed(keys, user_id, f"ed25519:{self_public}", self_signing)}})


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--homeserver", required=True)
    parser.add_argument("--manifest", required=True)
    asyncio.run(reset(parser.parse_args()))


if __name__ == "__main__":
    main()
