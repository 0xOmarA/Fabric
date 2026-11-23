"""EI verification driver for the nio base peer (EI 4.4 ``verify_driver``): the key verification framework, SAS
and secret sharing composed from the spec text over vodozemac's ``Sas`` and nio's Olm, for the parts nio itself
lacks (request/ready, the v2 MAC, cross-signing secrets, N1).

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/EI``. The driver is one device of a user: it
can publish a cross-signing identity and sign devices with it, speak each verification message by itself
(including deliberately wrong MACs), compute the short authentication strings and MACs itself from the spec's
HKDF info strings, and send or capture ``m.secret.send`` over nio's Olm sessions. Every to-device event the
peer receives is captured raw; decrypted Olm payloads nio does not handle (``m.secret.send``) are captured from
nio's Olm machine. None of this shares code with Fabric. Commands:

ext_ei_verify_identity    {"password": pw?, "sign_self": bool?}  generate master, self-signing and user-signing keys,
                                              upload them and (unless sign_self is false) sign this device; returns the
                                              public keys, this device's key and the seeds.
ext_ei_verify_sign_device {"device_id": id}   sign one of this user's devices with the self-signing key.
ext_ei_verify_device_key  {}                  this device's Ed25519 key.
ext_ei_verify_send        {"type", "user", "device", "content"}  one plaintext to-device event.
ext_ei_verify_await       {"type", "txn"?}     the next captured to-device event of that type (and transaction),
                                              long-polling /sync until it arrives, with no deadline; {"content", "sender"}.
ext_ei_verify_drain       {"timeout_s"?}       sync once and return every captured event not consumed yet.
ext_ei_sas_create         {"txn"}              a new SAS for the flow; {"key": our ephemeral public key}.
ext_ei_sas_commitment     {"txn", "start"}     the accept commitment over our key and the start content.
ext_ei_sas_check_commitment {"txn", "key", "start", "commitment"}  {"accepted": bool}.
ext_ei_sas_establish      {"txn", "key"}       the shared secret with the peer's ephemeral key.
ext_ei_sas_codes          {"txn", "starter": [user, device, key], "accepter": [user, device, key]}
                                              {"emoji": [7 indices], "decimals": [3 numbers]} (curve25519-hkdf-sha256).
ext_ei_sas_mac            {"txn", "sender": [user, device], "receiver": [user, device], "keys": [[id, value]],
                           "listed": [ids]?}  an m.key.verification.mac content (hkdf-hmac-sha256.v2); `listed`
                                              overrides the KEY_IDS list for crafted messages.
ext_ei_sas_check_mac      {"txn", "sender", "receiver", "mac", "expected": {id: value}}  vodozemac's verify_mac
                                              of each listed key against our copy and of KEY_IDS; {"accepted": bool}.
ext_ei_secret_request     {"name", "user", "device"}  a plaintext m.secret.request; {"request_id"}.
ext_ei_secret_send        {"request_id", "name", "user", "device"}  an Olm-encrypted m.secret.send with the held seed.
ext_ei_nio_forget         {"txn"}              drop nio's own SAS for a flow this driver speaks itself: nio makes one from
                                              every to-device start it receives and asserts on that flow's later MAC.
ext_ei_secret_received    {"request_id"}       sync once (no long poll) and say whether the secret answering the request
                                              arrived: {"received": bool, "secret": b64?}. The caller settles its own
                                              side first, so an absence is read after the answer would have been sent.

nio's own legacy to-device SAS (N1), each outgoing message optionally sent twice (`"duplicate": true`) so the peer
sees every event duplicated:

ext_ei_nio_track          {"user"}              query the user's devices into nio's store.
ext_ei_nio_sas_start      {"user", "device", "duplicate"?}  nio starts a request-less SAS; {"txn"}.
ext_ei_nio_sas_sync       {"duplicate"?, "timeout_s"?}  sync (nio reacts as it does) and send what nio queued.
ext_ei_nio_sas_accept     {"txn", "duplicate"?}  nio accepts a received start.
ext_ei_nio_sas_codes      {"txn"}               nio's emoji table indices and decimals.
ext_ei_nio_sas_confirm    {"txn", "duplicate"?}  nio confirms the codes and sends its MAC.
ext_ei_nio_sas_state      {"txn"}               {"known", "verified", "canceled", "device_verified"}.
"""

import datetime
import json
import uuid

import nio
import unpaddedbase64
import vodozemac
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


# The server-side timeout of each /sync while ext_ei_verify_await waits: the server answers as soon as an event arrives,
# and an empty answer only starts the next poll, so the wait ends on the event and never on a deadline here; a test whose
# event never comes hangs, and the runner's watchdog reports it (docs/TESTING.md 2, "Waiting").
AWAIT_LONG_POLL_MS = 30000


def public_b64(key):
    raw = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    return unpaddedbase64.encode_base64(raw)


def seed_b64(key):
    raw = key.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption())
    return unpaddedbase64.encode_base64(raw)


def canonical(obj):
    return nio.Api.to_canonical_json(obj)


def signed_bytes(obj):
    return canonical({k: v for k, v in obj.items() if k not in ("signatures", "unsigned")}).encode()


def add_signature(obj, user_id, key_id, signature):
    obj.setdefault("signatures", {}).setdefault(user_id, {})[key_id] = signature


def key_object(user_id, usage, key):
    b64 = public_b64(key)
    return {"user_id": user_id, "usage": [usage], "keys": {f"ed25519:{b64}": b64}}


async def request(peer, method, path, body):
    headers = {"Content-Type": "application/json", "Authorization": f"Bearer {peer.client.access_token}"}
    response = await peer.client.send(method, path, data=json.dumps(body), headers=headers)
    text = await response.text()
    return response.status, (json.loads(text) if text else {})


def state(peer):
    if not hasattr(peer, "ei_verify"):
        peer.ei_verify = {"events": [], "secrets": [], "sas": {}, "established": {}, "keys": {}}
        peer.client.add_to_device_callback(lambda event: capture(peer, event), nio.ToDeviceEvent)
        machine = peer.client.olm
        original = machine._handle_olm_event

        def handle(sender, sender_key, payload):
            if payload.get("type") == "m.secret.send":
                peer.ei_verify["secrets"].append({"sender": sender, "content": payload.get("content", {})})
            return original(sender, sender_key, payload)

        machine._handle_olm_event = handle
    return peer.ei_verify


def capture(peer, event):
    source = getattr(event, "source", {}) or {}
    peer.ei_verify["events"].append({"type": source.get("type"), "sender": source.get("sender"), "content": source.get("content", {})})


async def sync(peer, timeout_ms=0):
    # nio sends no `timeout` for 0 (`timeout or None`) and the server would long-poll for its default (30 s on tuwunel)
    # when nothing is new: a sync meant to return at once asks for 1 ms.
    response = await peer.client.sync(timeout=max(timeout_ms, 1))
    if isinstance(response, nio.ErrorResponse):
        raise RuntimeError(f"sync failed: {response}")


async def ext_ei_verify_identity(peer, args):
    state(peer)
    await peer._sync_and_keys(0, None)
    user_id = peer.client.user_id
    master, self_signing, user_signing = Ed25519PrivateKey.generate(), Ed25519PrivateKey.generate(), Ed25519PrivateKey.generate()
    master_id = f"ed25519:{public_b64(master)}"
    objects = [key_object(user_id, "master", master), key_object(user_id, "self_signing", self_signing),
               key_object(user_id, "user_signing", user_signing)]
    for obj in objects[1:]:
        add_signature(obj, user_id, master_id, unpaddedbase64.encode_base64(master.sign(signed_bytes(obj))))
    body = {"master_key": objects[0], "self_signing_key": objects[1], "user_signing_key": objects[2]}
    path = "/_matrix/client/v3/keys/device_signing/upload"
    status, answer = await request(peer, "POST", path, body)
    if status == 401 and "password" in args:
        body["auth"] = {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user_id},
                        "password": args["password"], "session": answer.get("session")}
        status, answer = await request(peer, "POST", path, body)
    if status != 200:
        raise RuntimeError(f"device_signing/upload answered {status}: {answer}")
    peer.ei_verify["keys"] = {"m.cross_signing.master": master, "m.cross_signing.self_signing": self_signing,
                              "m.cross_signing.user_signing": user_signing}
    if args.get("sign_self", True):
        await sign_device(peer, peer.client.device_id)
    return {"master": public_b64(master), "self_signing": public_b64(self_signing), "user_signing": public_b64(user_signing),
            "device_key": peer.client.olm.account.identity_keys["ed25519"],
            "seeds": {name: seed_b64(key) for name, key in peer.ei_verify["keys"].items()}}


async def sign_device(peer, device_id):
    user_id = peer.client.user_id
    status, answer = await request(peer, "POST", "/_matrix/client/v3/keys/query", {"device_keys": {user_id: [device_id]}})
    if status != 200:
        raise RuntimeError(f"keys/query answered {status}: {answer}")
    device = answer["device_keys"][user_id][device_id]
    key = peer.ei_verify["keys"]["m.cross_signing.self_signing"]
    upload = {k: v for k, v in device.items() if k not in ("signatures", "unsigned")}
    add_signature(upload, user_id, f"ed25519:{public_b64(key)}", unpaddedbase64.encode_base64(key.sign(signed_bytes(device))))
    status, answer = await request(peer, "POST", "/_matrix/client/v3/keys/signatures/upload", {user_id: {device_id: upload}})
    if status != 200 or answer.get("failures"):
        raise RuntimeError(f"signatures/upload answered {status}: {answer}")


async def ext_ei_verify_device_key(peer, args):
    state(peer)
    return {"key": peer.client.olm.account.identity_keys["ed25519"]}


async def ext_ei_verify_sign_device(peer, args):
    state(peer)
    await sign_device(peer, args["device_id"])
    return {}


async def ext_ei_verify_send(peer, args):
    state(peer)
    message = nio.event_builders.ToDeviceMessage(args["type"], args["user"], args["device"], args["content"])
    response = await peer.client.to_device(message, str(uuid.uuid4()))
    if isinstance(response, nio.ErrorResponse):
        raise RuntimeError(f"to-device send failed: {response}")
    return {}


def take(peer, kind, txn):
    events = peer.ei_verify["events"]
    for index, event in enumerate(events):
        if event["type"] != kind:
            continue
        if txn is not None and event["content"].get("transaction_id") != txn:
            continue
        return events.pop(index)
    return None


async def ext_ei_verify_await(peer, args):
    state(peer)
    while True:
        found = take(peer, args["type"], args.get("txn"))
        if found is not None:
            return {"content": found["content"], "sender": found["sender"]}
        await sync(peer, AWAIT_LONG_POLL_MS)


async def ext_ei_verify_drain(peer, args):
    state(peer)
    await sync(peer, int(float(args.get("timeout_s", 0)) * 1000))
    events, peer.ei_verify["events"] = peer.ei_verify["events"], []
    return {"events": events}


async def ext_ei_sas_create(peer, args):
    sas = vodozemac.Sas()
    state(peer)["sas"][args["txn"]] = sas
    return {"key": sas.public_key.to_base64()}


def commitment(key, start):
    import hashlib
    digest = hashlib.sha256((key + canonical(start)).encode()).digest()
    return unpaddedbase64.encode_base64(digest)


async def ext_ei_sas_commitment(peer, args):
    sas = state(peer)["sas"][args["txn"]]
    return {"commitment": commitment(sas.public_key.to_base64(), args["start"])}


async def ext_ei_sas_check_commitment(peer, args):
    return {"accepted": commitment(args["key"], args["start"]) == args["commitment"]}


async def ext_ei_sas_establish(peer, args):
    driver = state(peer)
    sas = driver["sas"][args["txn"]]
    driver["established"][args["txn"]] = sas.diffie_hellman(vodozemac.Curve25519PublicKey.from_base64(args["key"]))
    return {}


async def ext_ei_sas_codes(peer, args):
    established = state(peer)["established"][args["txn"]]
    starter, accepter = args["starter"], args["accepter"]
    info = "|".join(["MATRIX_KEY_VERIFICATION_SAS", *starter, *accepter, args["txn"]])
    codes = established.bytes(info)
    return {"emoji": list(codes.emoji_indices), "decimals": list(codes.decimals)}


def mac_info(sender, receiver, txn):
    return "MATRIX_KEY_VERIFICATION_MAC" + sender[0] + sender[1] + receiver[0] + receiver[1] + txn


async def ext_ei_sas_mac(peer, args):
    established = state(peer)["established"][args["txn"]]
    info = mac_info(args["sender"], args["receiver"], args["txn"])
    macs = {key_id: established.calculate_mac(value, info + key_id) for key_id, value in args["keys"]}
    listed = args.get("listed") or [key_id for key_id, _ in args["keys"]]
    return {"content": {"transaction_id": args["txn"], "mac": macs,
                        "keys": established.calculate_mac(",".join(sorted(listed)), info + "KEY_IDS")}}


async def ext_ei_sas_check_mac(peer, args):
    established = state(peer)["established"][args["txn"]]
    info = mac_info(args["sender"], args["receiver"], args["txn"])
    mac = args["mac"]
    try:
        established.verify_mac(",".join(sorted(mac["mac"].keys())), info + "KEY_IDS", mac["keys"])
        for key_id, tag in mac["mac"].items():
            expected = args["expected"].get(key_id)
            if expected is None:
                return {"accepted": False, "error": f"unexpected key {key_id}"}
            established.verify_mac(expected, info + key_id, tag)
    except Exception as error:  # every vodozemac refusal is a reported decision
        return {"accepted": False, "error": f"{type(error).__name__}: {error}"}
    return {"accepted": True}


async def ext_ei_secret_request(peer, args):
    state(peer)
    request_id = str(uuid.uuid4())
    content = {"action": "request", "name": args["name"], "requesting_device_id": peer.client.device_id, "request_id": request_id}
    await ext_ei_verify_send(peer, {"type": "m.secret.request", "user": args["user"], "device": args["device"], "content": content})
    return {"request_id": request_id}


async def olm_device(peer, user_id, device_id):
    machine = peer.client.olm
    machine.users_for_key_query.add(user_id)
    response = await peer.client.keys_query()
    if isinstance(response, nio.ErrorResponse) and user_id not in machine.device_store.users:
        raise RuntimeError(f"keys/query failed: {response}")
    device = machine.device_store[user_id][device_id]
    if machine.session_store.get(device.curve25519) is None:
        claimed = await peer.client.keys_claim({user_id: [device_id]})
        if isinstance(claimed, nio.ErrorResponse):
            raise RuntimeError(f"keys/claim failed: {claimed}")
    session = machine.session_store.get(device.curve25519)
    if session is None:
        raise RuntimeError("no Olm session to the device")
    return device, session


async def ext_ei_secret_send(peer, args):
    key = state(peer)["keys"][args["name"]]
    return await send_secret(peer, args, seed_b64(key))


async def ext_ei_secret_send_backup(peer, args):
    return await send_secret(peer, args, args["backup_secret"])


async def send_secret(peer, args, secret):
    device, session = await olm_device(peer, args["user"], args["device"])
    content = {"request_id": args["request_id"], "secret": secret}
    payload = peer.client.olm._olm_encrypt(session, device, "m.secret.send", content)
    message = nio.event_builders.ToDeviceMessage("m.room.encrypted", args["user"], args["device"], payload)
    response = await peer.client.to_device(message, str(uuid.uuid4()))
    if isinstance(response, nio.ErrorResponse):
        raise RuntimeError(f"to-device send failed: {response}")
    return {}


async def ext_ei_nio_forget(peer, args):
    state(peer)
    peer.client.key_verifications.pop(args["txn"], None)
    return {}


async def ext_ei_secret_received(peer, args):
    driver = state(peer)
    await sync(peer, 0)
    for secret in driver["secrets"]:
        if secret["content"].get("request_id") == args["request_id"]:
            return {"received": True, "secret": secret["content"].get("secret")}
    return {"received": False}


async def send_twice_or_once(peer, message, duplicate):
    for _ in range(2 if duplicate else 1):
        response = await peer.client.to_device(message, str(uuid.uuid4()))
        if isinstance(response, nio.ErrorResponse):
            raise RuntimeError(f"to-device send failed: {response}")


async def ext_ei_nio_track(peer, args):
    machine = peer.client.olm
    machine.users_for_key_query.add(args["user"])
    response = await peer.client.keys_query()
    if isinstance(response, nio.ErrorResponse):
        raise RuntimeError(f"keys/query failed: {response}")
    return {"devices": sorted(machine.device_store[args["user"]].keys())}


async def ext_ei_nio_sas_start(peer, args):
    device = peer.client.olm.device_store[args["user"]][args["device"]]
    message = peer.client.create_key_verification(device)
    await send_twice_or_once(peer, message, args.get("duplicate", False))
    return {"txn": message.content["transaction_id"]}


async def ext_ei_nio_sas_sync(peer, args):
    await sync(peer, int(float(args.get("timeout_s", 0)) * 1000))
    outgoing, peer.client.olm.outgoing_to_device_messages = list(peer.client.olm.outgoing_to_device_messages), []
    for message in outgoing:
        await send_twice_or_once(peer, message, args.get("duplicate", False))
    return {"sent": [message.type for message in outgoing], "flows": sorted(peer.client.key_verifications.keys())}


async def ext_ei_nio_sas_accept(peer, args):
    message = peer.client.key_verifications[args["txn"]].accept_verification()
    await send_twice_or_once(peer, message, args.get("duplicate", False))
    return {}


async def ext_ei_nio_sas_codes(peer, args):
    sas = peer.client.key_verifications[args["txn"]]
    return {"emoji": [nio.crypto.Sas.emoji.index(entry) for entry in sas.get_emoji()], "decimals": list(sas.get_decimals())}


async def ext_ei_nio_sas_confirm(peer, args):
    message = peer.client.confirm_key_verification(args["txn"])
    await send_twice_or_once(peer, message, args.get("duplicate", False))
    return {}


async def ext_ei_nio_sas_state(peer, args):
    sas = peer.client.key_verifications.get(args["txn"])
    if sas is None:
        return {"known": False}
    device = sas.other_olm_device
    return {"known": True, "verified": bool(sas.verified), "canceled": bool(sas.canceled),
            "device_verified": bool(peer.client.olm.is_device_verified(device))}


def register(peer):
    # nio's SAS flows expire on real time (a minute between events, five minutes in all) and nio's sync drops an
    # expired flow, while the Mac under test runs on a simulated clock: on a loaded Mac the flow was gone before the
    # test's next step reached it (a KeyError on the transaction). The peer keeps its flows for a test's whole length.
    nio.crypto.Sas._max_age = datetime.timedelta(hours=2)
    nio.crypto.Sas._max_event_timeout = datetime.timedelta(hours=2)
    for name, command in list(globals().items()):
        if name.startswith(("ext_ei_verify_", "ext_ei_sas_", "ext_ei_secret_", "ext_ei_nio_")):
            peer.commands[name] = command
