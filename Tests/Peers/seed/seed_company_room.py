"""Seeds Synapse with one encrypted room of a company's shape for the large-room send measurement
(``LargeRoomSendReportTests``): the account under test and ``--users`` colleagues, each colleague with ``--devices``
devices whose keys are uploaded (signed device keys, two signed one-time keys and a fallback key, made with
vodozemac), all joined to one encrypted room the account under test created.

The colleagues fall in four groups, in this order:

- ``changing``: cross-signed, every device signed by its owner; ``reset_identities.py`` gives them a new identity
  during the measurement, after the app has seen the first one.
- ``half_signed``: cross-signed, but only the first device is signed by its owner; the others are devices a
  cross-signed user never verified.
- ``unsigned``: never cross-signed.
- ``signed``: the rest, cross-signed with every device signed.

Cross-signing keys are vodozemac accounts used only for their Ed25519 key, which is all a cross-signing key is.

    python seed_company_room.py --homeserver http://127.0.0.1:8008 --registration-token TOKEN --manifest out.json \\
        --users 300 --devices 2 --unsigned 60 --half-signed 30 --changing 10
"""

import argparse
import asyncio
import json
import secrets
import sys

import aiohttp
import vodozemac

RETRIES = 6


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

    async def register(self, localpart, password, registration_token, inhibit_login):
        """Synapse's registration: the token stage, then ``m.login.dummy``."""
        body = {"username": localpart, "password": password, "inhibit_login": inhibit_login}
        status, first = await self.call("POST", "/_matrix/client/v3/register", body=body, accept=(200, 401))
        if status == 200:
            return first
        body["auth"] = {"type": "m.login.registration_token", "token": registration_token, "session": first["session"]}
        status, answer = await self.call("POST", "/_matrix/client/v3/register", body=body, accept=(200, 401))
        if status == 401:
            body["auth"] = {"type": "m.login.dummy", "session": first["session"]}
            _, answer = await self.call("POST", "/_matrix/client/v3/register", body=body)
        return answer

    async def login(self, user_id, password, device_name):
        _, answer = await self.call(
            "POST", "/_matrix/client/v3/login",
            body={"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user_id}, "password": password,
                  "initial_device_display_name": device_name})
        return answer


def canonical(value):
    """Matrix canonical JSON."""
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def signed(value, user_id, key_id, signer):
    """``value`` with ``signer``'s signature under ``key_id`` added (signatures and unsigned excluded from what is signed)."""
    bare = {key: item for key, item in value.items() if key not in ("signatures", "unsigned")}
    signature = signer.sign(canonical(bare).encode()).to_base64()
    out = dict(value)
    signatures = {user: dict(keys) for user, keys in value.get("signatures", {}).items()}
    signatures.setdefault(user_id, {})[key_id] = signature
    out["signatures"] = signatures
    return out


async def cross_sign(server, colleague, devices_to_sign):
    """Gives ``colleague`` a new identity (master, self-signing and user-signing keys, each a vodozemac account's
    Ed25519 key) and signs the device keys of ``devices_to_sign`` with the self-signing key."""
    user_id = colleague["user_id"]
    token = colleague["devices"][0]["access_token"]
    master, self_signing, user_signing = vodozemac.Account(), vodozemac.Account(), vodozemac.Account()
    master_public = master.ed25519_key.to_base64()
    master_key = {"user_id": user_id, "usage": ["master"], "keys": {f"ed25519:{master_public}": master_public}}
    master_key = signed(master_key, user_id, f"ed25519:{colleague['devices'][0]['device_id']}", colleague["devices"][0]["signer"])

    def by_master(usage, account):
        public = account.ed25519_key.to_base64()
        key = {"user_id": user_id, "usage": [usage], "keys": {f"ed25519:{public}": public}}
        return signed(key, user_id, f"ed25519:{master_public}", master)

    body = {"master_key": master_key, "self_signing_key": by_master("self_signing", self_signing),
            "user_signing_key": by_master("user_signing", user_signing)}
    status, answer = await server.call("POST", "/_matrix/client/v3/keys/device_signing/upload", token=token, body=body, accept=(200, 401))
    if status == 401:
        body["auth"] = {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user_id},
                        "password": colleague["password"], "session": answer.get("session")}
        await server.call("POST", "/_matrix/client/v3/keys/device_signing/upload", token=token, body=body)
    self_public = self_signing.ed25519_key.to_base64()
    signatures = {user_id: {}}
    for device in devices_to_sign:
        signatures[user_id][device["device_id"]] = signed(device["keys"], user_id, f"ed25519:{self_public}", self_signing)
    if devices_to_sign:
        await server.call("POST", "/_matrix/client/v3/keys/signatures/upload", token=token, body=signatures)
    return master_public


async def seed(arguments):
    timeout = aiohttp.ClientTimeout(total=None, sock_read=300)
    async with aiohttp.ClientSession(timeout=timeout, connector=aiohttp.TCPConnector(limit=0)) as session:
        server = Server(session, arguments.homeserver, arguments.parallel)
        main_password = "pw-" + secrets.token_hex(12)
        main = await server.register("main", main_password, arguments.registration_token, inhibit_login=False)
        main_record = {"user_id": main["user_id"], "device_id": main["device_id"], "access_token": main["access_token"],
                       "password": main_password}
        log(f"registering {arguments.users} colleagues with {arguments.devices} devices each")
        colleagues = list(await gather(colleague(server, index, arguments) for index in range(arguments.users)))
        groups = {}
        start = 0
        for name, count in (("changing", arguments.changing), ("half_signed", arguments.half_signed), ("unsigned", arguments.unsigned)):
            groups[name] = list(range(start, start + count))
            start += count
        groups["signed"] = list(range(start, len(colleagues)))
        log("cross-signing the colleagues of every group but `unsigned`")

        async def sign(index):
            person = colleagues[index]
            if index in groups["unsigned"]:
                return
            devices = person["devices"][:1] if index in groups["half_signed"] else person["devices"]
            person["master_key"] = await cross_sign(server, person, devices)

        await gather(sign(index) for index in range(len(colleagues)))
        log("creating the room and joining everyone")
        body = {"preset": "private_chat", "name": "Company", "visibility": "private",
                "initial_state": [{"type": "m.room.encryption", "state_key": "", "content": {"algorithm": "m.megolm.v1.aes-sha2"}}],
                "power_level_content_override": {"invite": 0}}
        _, created = await server.call("POST", "/_matrix/client/v3/createRoom", token=main["access_token"], body=body)
        room = created["room_id"]
        await gather(server.call("POST", f"/_matrix/client/v3/rooms/{room}/invite", token=main["access_token"],
                                 body={"user_id": person["user_id"]}) for person in colleagues)
        await gather(server.call("POST", f"/_matrix/client/v3/join/{room}", token=person["devices"][0]["access_token"], body={})
                     for person in colleagues)
        manifest = {
            "server_name": main["user_id"].split(":", 1)[1],
            "main": main_record,
            "room": room,
            "groups": groups,
            "colleagues": [
                {"user_id": person["user_id"], "password": person["password"],
                 "devices": [{"device_id": device["device_id"], "access_token": device["access_token"]} for device in person["devices"]]}
                for person in colleagues
            ],
        }
        with open(arguments.manifest, "w", encoding="utf-8") as handle:
            json.dump(manifest, handle)
        log(f"seeded {len(colleagues)} colleagues, {sum(len(p['devices']) for p in colleagues)} devices, in {room}")


async def colleague(server, index, arguments):
    """Registers colleague ``index`` without a device, then signs it in ``--devices`` times and uploads each device's keys."""
    password = "pw-" + secrets.token_hex(12)
    answer = await server.register(f"colleague{index:03d}", password, arguments.registration_token, inhibit_login=True)
    user_id = answer["user_id"]
    devices = []
    for number in range(arguments.devices):
        login = await server.login(user_id, password, f"device {number}")
        signer = vodozemac.Account()
        keys = await upload_device_keys_with(server, user_id, login["device_id"], login["access_token"], signer)
        devices.append({"device_id": login["device_id"], "access_token": login["access_token"], "keys": keys, "signer": signer})
    return {"user_id": user_id, "password": password, "devices": devices}


async def upload_device_keys_with(server, user_id, device_id, token, account):
    """Uploads ``account``'s device keys, two signed one-time keys and a signed fallback key; the account is kept to sign
    the colleague's master key."""
    ed25519 = account.ed25519_key.to_base64()
    curve25519 = account.curve25519_key.to_base64()
    device_key_id = f"ed25519:{device_id}"
    device_keys = signed({
        "user_id": user_id, "device_id": device_id,
        "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
        "keys": {f"curve25519:{device_id}": curve25519, f"ed25519:{device_id}": ed25519},
    }, user_id, device_key_id, account)
    account.generate_one_time_keys(2)
    one_time = {f"signed_curve25519:{key_id}": signed({"key": key.to_base64()}, user_id, device_key_id, account)
                for key_id, key in account.one_time_keys.items()}
    account.generate_fallback_key()
    fallback = {f"signed_curve25519:{key_id}": signed({"key": key.to_base64(), "fallback": True}, user_id, device_key_id, account)
                for key_id, key in account.fallback_key.items()}
    account.mark_keys_as_published()
    await server.call("POST", "/_matrix/client/v3/keys/upload", token=token,
                      body={"device_keys": device_keys, "one_time_keys": one_time, "fallback_keys": fallback})
    return device_keys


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
    parser.add_argument("--devices", type=int, default=2)
    parser.add_argument("--unsigned", type=int, default=60)
    parser.add_argument("--half-signed", type=int, default=30)
    parser.add_argument("--changing", type=int, default=10)
    parser.add_argument("--parallel", type=int, default=24)
    asyncio.run(seed(parser.parse_args()))


if __name__ == "__main__":
    main()
