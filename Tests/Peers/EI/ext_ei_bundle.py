"""EI history-bundle driver for the nio base peer (EI 4.4 ``bundle_driver``): receives ``m.room_key_bundle`` over
nio's own Olm, downloads the bundle with an authenticated media request, opens it with nio's
``decrypt_attachment`` (which checks the SHA-256 before returning a byte) and reports what it holds.

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/EI``. The parsing follows the spec text
("Sharing keys between users", ``room_key_bundle.yaml``) and shares no code with Fabric. Commands:

ext_ei_bundle_await  {}                sync once and take the next ``m.room_key_bundle`` that arrived over Olm and was
                                       not taken yet, then download, check and decrypt it; returns {"room_id",
                                       "sender", "sender_device_keys": bool,
                                       "room_keys": [{"session_id", "room_id", "shared_history"?}],
                                       "withheld": [{"session_id", "code"}]}. The caller asks once the sender's
                                       to-device request has been answered, so the bundle is on the server: none
                                       after the sync is an error at once, never a wait.
ext_ei_bundle_count  {}                sync once and return {"count": bundles received so far}.
ext_ei_bundle_share  {"room", "user_id", "device_id"}
                                       the sharing side, for a recipient that is not cross-signed (a guest, EI 1.36):
                                       every inbound session nio holds for ``room``, exported at its first known
                                       index, as a bundle file encrypted with nio's ``encrypt_attachment``, uploaded
                                       (``POST /_matrix/media/v3/upload``) and announced by an ``m.room_key_bundle``
                                       sent over nio's Olm session with that device; returns {"session_ids", "mxc"}.
"""

import json

import nio
from nio.crypto.attachments import decrypt_attachment, encrypt_attachment
from nio.event_builders import ToDeviceMessage


def state(peer):
    if not hasattr(peer, "ei_bundle"):
        peer.ei_bundle = {"bundles": [], "taken": 0}
        machine = peer.client.olm
        original = machine._handle_olm_event

        def handle(sender, sender_key, payload):
            if payload.get("type") == "m.room_key_bundle":
                peer.ei_bundle["bundles"].append({
                    "sender": sender,
                    "content": payload.get("content", {}),
                    "sender_device_keys": isinstance(payload.get("sender_device_keys"), dict),
                })
            return original(sender, sender_key, payload)

        machine._handle_olm_event = handle
    return peer.ei_bundle


async def download(peer, mxc):
    server, media = mxc[len("mxc://"):].split("/", 1)
    headers = {"Authorization": f"Bearer {peer.client.access_token}"}
    response = await peer.client.send("GET", f"/_matrix/client/v1/media/download/{server}/{media}", headers=headers)
    body = await response.read()
    if response.status != 200:
        raise RuntimeError(f"media download answered {response.status}: {body[:200]!r}")
    return body


async def ext_ei_bundle_await(peer, args):
    bundles = state(peer)
    if len(bundles["bundles"]) <= bundles["taken"]:
        await peer._sync_and_keys(0, None)
    if len(bundles["bundles"]) <= bundles["taken"]:
        raise RuntimeError("no m.room_key_bundle arrived by the sync after the share")
    received = bundles["bundles"][bundles["taken"]]
    bundles["taken"] += 1
    file = received["content"]["file"]
    ciphertext = await download(peer, file["url"])
    plaintext = decrypt_attachment(ciphertext, file["key"]["k"], file["hashes"]["sha256"], file["iv"])
    bundle = json.loads(plaintext)
    return {
        "room_id": received["content"]["room_id"],
        "sender": received["sender"],
        "sender_device_keys": received["sender_device_keys"],
        "room_keys": [{"session_id": key["session_id"], "room_id": key["room_id"]} for key in bundle.get("room_keys", [])],
        "withheld": [{"session_id": item.get("session_id"), "code": item.get("code")} for item in bundle.get("withheld", [])],
    }


async def ext_ei_bundle_count(peer, args):
    bundles = state(peer)
    await peer._sync_and_keys(0, None)
    return {"count": len(bundles["bundles"])}


async def recipient(peer, user_id, device_id):
    client = peer.client
    device = next((d for d in client.device_store.active_user_devices(user_id) if d.id == device_id), None)
    if device is None:
        client.olm.users_for_key_query.add(user_id)
        peer.require(await client.keys_query())
        device = next((d for d in client.device_store.active_user_devices(user_id) if d.id == device_id), None)
    if device is None:
        raise RuntimeError(f"nio does not know device {device_id} of {user_id}")
    session = client.olm.session_store.get(device.curve25519)
    if session is None:
        peer.require(await client.keys_claim({user_id: [device_id]}))
        session = client.olm.session_store.get(device.curve25519)
    if session is None:
        raise RuntimeError(f"no Olm session with {user_id} {device_id}")
    return device, session


async def ext_ei_bundle_share(peer, args):
    client = peer.client
    room = args["room"]
    await peer._sync_and_keys(0, None)
    sessions = [session for session in client.olm.inbound_group_store if session.room_id == room]
    keys = [{"algorithm": "m.megolm.v1.aes-sha2", "room_id": room, "sender_key": session.sender_key, "session_id": session.id,
             "session_key": session.export_session(session.first_known_index), "sender_claimed_keys": {"ed25519": session.ed25519}}
            for session in sessions]
    ciphertext, info = encrypt_attachment(json.dumps({"room_keys": keys}).encode("utf-8"))
    headers = {"Authorization": f"Bearer {client.access_token}", "Content-Type": "application/octet-stream"}
    response = await client.send("POST", "/_matrix/media/v3/upload", data=ciphertext, headers=headers)
    answer = await response.json()
    if response.status != 200:
        raise RuntimeError(f"bundle upload answered {response.status}: {answer}")
    mxc = answer["content_uri"]
    file = {"url": mxc, "key": info["key"], "iv": info["iv"], "hashes": info["hashes"], "v": info["v"]}
    device, session = await recipient(peer, args["user_id"], args["device_id"])
    content = client.olm._olm_encrypt(session, device, "m.room_key_bundle", {"room_id": room, "file": file})
    peer.require(await client.to_device(ToDeviceMessage("m.room.encrypted", device.user_id, device.id, content)))
    return {"session_ids": [session.id for session in sessions], "mxc": mxc}


def register(peer):
    peer.commands["ext_ei_bundle_share"] = ext_ei_bundle_share
    peer.commands["ext_ei_bundle_await"] = ext_ei_bundle_await
    peer.commands["ext_ei_bundle_count"] = ext_ei_bundle_count
