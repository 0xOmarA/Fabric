"""EI device-listing commands for the nio base peer (the owner's report 9, 2026-11-22): a device whose listing
carries more than the two keys named for it, as some clients upload, with its own signature over all of them.

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/EI``. Commands:

ext_ei_upload_listing_extras  {"extra_keys": {key_id: key}, "extra_fields": {name: value}}
                             upload the peer's device keys again with ``extra_keys`` added to ``keys`` and
                             ``extra_fields`` added to the object, signed by the device's own Ed25519 key over the
                             whole object, so the server lists the device in that shape; returns {"status"}.
"""

import json


async def ext_ei_upload_listing_extras(peer, args):
    machine = peer.client.olm
    device = machine.device_id
    keys = {
        "curve25519:" + device: machine.account.identity_keys["curve25519"],
        "ed25519:" + device: machine.account.identity_keys["ed25519"],
    }
    keys.update(args.get("extra_keys", {}))
    device_keys = {
        "algorithms": machine._algorithms,
        "device_id": device,
        "user_id": machine.user_id,
        "keys": keys,
    }
    device_keys.update(args.get("extra_fields", {}))
    signature = machine.sign_json(device_keys)
    device_keys["signatures"] = {machine.user_id: {"ed25519:" + device: signature}}
    response = await peer.call(
        "raw_request",
        {"method": "POST", "path": "/_matrix/client/v3/keys/upload", "body": {"device_keys": device_keys}},
    )
    if response["status"] != 200:
        raise RuntimeError("keys/upload answered " + str(response["status"]) + ": " + response["body"])
    return {"status": response["status"], "uploaded": json.loads(json.dumps(device_keys))["keys"]}


def register(peer):
    peer.commands["ext_ei_upload_listing_extras"] = ext_ei_upload_listing_extras
