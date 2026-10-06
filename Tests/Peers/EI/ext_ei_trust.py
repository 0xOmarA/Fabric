"""EI trust commands for the nio base peer (EI 4.4): cross-signing identities nio itself cannot publish (N1), and
device-key objects a malicious server would substitute.

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/EI``. Keys are pyca/cryptography Ed25519 keys,
objects are signed over nio's canonical JSON (``nio.Api.to_canonical_json``), and requests go through nio's own
HTTP client with the peer's access token, so none of this shares code with Fabric. Commands:

ext_ei_xsign_bootstrap    {"password": pw?}  generate master, self-signing and user-signing keys and upload them
                                             (``POST /keys/device_signing/upload``; replacing an identity needs
                                             user-interactive auth, answered with the password); returns
                                             ``{"master": b64, "self_signing": b64}``.
ext_ei_xsign_sign_device  {"device_id": id}  sign one of the peer user's devices with the current self-signing key
                                             (``POST /keys/signatures/upload``).
ext_ei_forge_device_keys  {"user_id": u, "device_id": d}  a ``device_keys`` object for that user and device with
                                             fresh keys, validly self-signed by a fresh vodozemac account.
"""

import json

import nio
import unpaddedbase64
import vodozemac
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


def public_b64(key):
    raw = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    return unpaddedbase64.encode_base64(raw)


def signed_bytes(obj):
    stripped = {k: v for k, v in obj.items() if k not in ("signatures", "unsigned")}
    return nio.Api.to_canonical_json(stripped).encode()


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


async def ext_ei_xsign_bootstrap(peer, args):
    user_id = peer.client.user_id
    master, self_signing, user_signing = Ed25519PrivateKey.generate(), Ed25519PrivateKey.generate(), Ed25519PrivateKey.generate()
    master_id = f"ed25519:{public_b64(master)}"
    master_obj = key_object(user_id, "master", master)
    self_obj = key_object(user_id, "self_signing", self_signing)
    user_obj = key_object(user_id, "user_signing", user_signing)
    for obj in (self_obj, user_obj):
        add_signature(obj, user_id, master_id, unpaddedbase64.encode_base64(master.sign(signed_bytes(obj))))
    body = {"master_key": master_obj, "self_signing_key": self_obj, "user_signing_key": user_obj}
    path = "/_matrix/client/v3/keys/device_signing/upload"
    status, answer = await request(peer, "POST", path, body)
    if status == 401 and "password" in args:
        body["auth"] = {
            "type": "m.login.password",
            "identifier": {"type": "m.id.user", "user": user_id},
            "password": args["password"],
            "session": answer.get("session"),
        }
        status, answer = await request(peer, "POST", path, body)
    if status != 200:
        raise RuntimeError(f"device_signing/upload answered {status}: {answer}")
    peer.ei_self_signing = self_signing
    return {"master": public_b64(master), "self_signing": public_b64(self_signing)}


async def ext_ei_xsign_sign_device(peer, args):
    user_id = peer.client.user_id
    device_id = args["device_id"]
    status, answer = await request(peer, "POST", "/_matrix/client/v3/keys/query", {"device_keys": {user_id: [device_id]}})
    if status != 200:
        raise RuntimeError(f"keys/query answered {status}: {answer}")
    device = answer["device_keys"][user_id][device_id]
    key = peer.ei_self_signing
    signature = unpaddedbase64.encode_base64(key.sign(signed_bytes(device)))
    upload = {k: v for k, v in device.items() if k not in ("signatures", "unsigned")}
    add_signature(upload, user_id, f"ed25519:{public_b64(key)}", signature)
    status, answer = await request(peer, "POST", "/_matrix/client/v3/keys/signatures/upload", {user_id: {device_id: upload}})
    if status != 200 or answer.get("failures"):
        raise RuntimeError(f"signatures/upload answered {status}: {answer}")
    return {}


async def ext_ei_forge_device_keys(peer, args):
    user_id, device_id = args["user_id"], args["device_id"]
    account = vodozemac.Account()
    obj = {
        "user_id": user_id,
        "device_id": device_id,
        "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
        "keys": {
            f"curve25519:{device_id}": account.curve25519_key.to_base64(),
            f"ed25519:{device_id}": account.ed25519_key.to_base64(),
        },
    }
    add_signature(obj, user_id, f"ed25519:{device_id}", account.sign(signed_bytes(obj)).to_base64())
    return {"device_keys": obj}


def register(peer):
    peer.commands["ext_ei_xsign_bootstrap"] = ext_ei_xsign_bootstrap
    peer.commands["ext_ei_xsign_sign_device"] = ext_ei_xsign_sign_device
    peer.commands["ext_ei_forge_device_keys"] = ext_ei_forge_device_keys
