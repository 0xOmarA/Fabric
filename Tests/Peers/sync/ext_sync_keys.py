"""Sync engine key-delivery commands for the nio base peer (DC 18.1 C87, 18.3; attack R2-PERFORMANCE-11).

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/sync``. The Megolm sessions, the Olm encryption
of every to-device message and the forwarded-key content are nio's own (``OutboundGroupSession``, ``_olm_encrypt``,
``_encrypt_forwarding_key``), so none of this shares code with Fabric. Commands:

ext_sync_send_withheld   {"room": id, "count": n, "user_id": u, "device_id": d, "bodies": [text]?,
                          "mentions": [user]?, "per_session": k?}
                         send ``count`` text messages into ``room``, ``k`` (default 1) in each Megolm session, a new
                         session every ``k`` messages, whose key nio shares with every device of the room except
                         ``d`` of ``u``; the room key of each session at index 0 is kept for
                         ``ext_sync_release_held``. Returns
                         ``{"sent": [{"event_id": e, "session_id": s}]}``.
ext_sync_release_held    {"session_ids": [s], "user_id": u, "device_id": d}
                         send the kept ``m.room_key`` of each session to ``d`` of ``u`` over nio's Olm session
                         with that device (claimed first when nio has none). Returns ``{"released": n}``.
ext_sync_block_device    {"user_id": u, "device_id": d}
                         blacklist ``d`` of ``u`` in nio's store (nio's own setting): nio's sharing skips the device,
                         so every message nio sends from then on is withheld from it. nio 0.26 sends no
                         ``m.room_key.withheld`` itself.
ext_sync_send_withheld_notice  {"room": id, "user_id": u, "device_id": d, "code": c}
                         send ``d`` of ``u``, in clear through nio's to-device call as the specification sends it, an
                         ``m.room_key.withheld`` notice with code ``c`` about nio's current outbound session of ``room``,
                         naming nio's own Curve25519 key. Returns ``{"session_id": s}``.
ext_sync_verify_device   {"user_id": u, "device_id": d}
                         mark ``d`` of ``u`` verified in nio's store (querying keys first when nio does not know it),
                         so nio shares keys with it.
ext_sync_answer_key_requests  {"expect": n}
                         sync until ``n`` ``m.room_key_request`` requests from this user's other devices were
                         answered with ``m.forwarded_room_key`` for sessions nio holds. Each sync is a long poll the
                         server answers when the next request arrives (``LONG_POLL_MILLISECONDS`` is the server's
                         timeout, never a deadline of the command): the command ends on the requests it answered,
                         never on time, and a request that never comes leaves it to the runner's no-progress
                         watchdog (docs/TESTING.md section 2, Waiting). nio 0.25's
                         own handler requires the ``sender_key`` the specification deprecated (v1.3) and Fabric
                         leaves out, so the requests are matched here by room and session ID and the forwards are
                         built by nio's ``_encrypt_forwarding_key``. The forwards share one Olm chain, so they are
                         sent one at a time in encryption order: sent concurrently they would reach the server out
                         of order, beyond the skipped-message window an Olm receiver keeps. Returns
                         ``{"answered": n}``.
"""

import nio
from nio.event_builders import ToDeviceMessage

# The server timeout of each long poll of ``ext_sync_answer_key_requests``: the server answers as soon as a to-device
# event arrives, so this only bounds how long one empty answer takes before the next long poll.
LONG_POLL_MILLISECONDS = 30_000


def held_keys(peer):
    if not hasattr(peer, "sync_held_keys"):
        peer.sync_held_keys = {}
    return peer.sync_held_keys


async def ensure_device(peer, user_id, device_id):
    client = peer.client
    devices = client.device_store.active_user_devices(user_id)
    device = next((d for d in devices if d.id == device_id), None)
    if device is None:
        client.olm.users_for_key_query.add(user_id)
        peer.require(await client.keys_query())
        devices = client.device_store.active_user_devices(user_id)
        device = next((d for d in devices if d.id == device_id), None)
    if device is None:
        raise RuntimeError(f"nio does not know device {device_id} of {user_id}")
    return device


async def ensure_session(peer, device):
    client = peer.client
    session = client.olm.session_store.get(device.curve25519)
    if session is None:
        peer.require(await client.keys_claim({device.user_id: [device.id]}))
        session = client.olm.session_store.get(device.curve25519)
    if session is None:
        raise RuntimeError(f"no Olm session with {device.user_id} {device.id}")
    return session


async def ext_sync_send_withheld(peer, args):
    client = peer.client
    room = args["room"]
    withheld = (args["user_id"], args["device_id"])
    bodies = args.get("bodies") or [f"withheld {index}" for index in range(args["count"])]
    mentions = args.get("mentions") or []
    per_session = args.get("per_session") or 1
    if room not in client.rooms:
        await peer._sync_and_keys(0, None)
    sent = []
    for index in range(args["count"]):
        if index % per_session == 0:
            client.olm.outbound_group_sessions.pop(room, None)
            client.olm.create_outbound_group_session(room)
            session = client.olm.outbound_group_sessions[room]
            held_keys(peer)[session.id] = {
                "algorithm": "m.megolm.v1.aes-sha2",
                "room_id": room,
                "session_id": session.id,
                "session_key": session.session_key,
            }
            session.users_shared_with.add(withheld)
        content = {"msgtype": "m.text", "body": bodies[index]}
        if mentions:
            content["m.mentions"] = {"user_ids": mentions}
        response = peer.require(await client.room_send(room, "m.room.message", content, ignore_unverified_devices=True))
        sent.append({"event_id": response.event_id, "session_id": session.id})
    return {"sent": sent}


async def ext_sync_release_held(peer, args):
    client = peer.client
    device = await ensure_device(peer, args["user_id"], args["device_id"])
    session = await ensure_session(peer, device)
    released = 0
    for session_id in args["session_ids"]:
        content = held_keys(peer)[session_id]
        olm_dict = client.olm._olm_encrypt(session, device, "m.room_key", content)
        message = ToDeviceMessage("m.room.encrypted", device.user_id, device.id, olm_dict)
        peer.require(await client.to_device(message))
        released += 1
    return {"released": released}


async def ext_sync_block_device(peer, args):
    device = await ensure_device(peer, args["user_id"], args["device_id"])
    peer.client.blacklist_device(device)
    return {"blocked": True}


async def ext_sync_send_withheld_notice(peer, args):
    client = peer.client
    room = args["room"]
    session = client.olm.outbound_group_sessions.get(room)
    if session is None:
        raise RuntimeError(f"nio holds no outbound session of {room}")
    content = {
        "algorithm": "m.megolm.v1.aes-sha2",
        "room_id": room,
        "session_id": session.id,
        "sender_key": client.olm.account.identity_keys["curve25519"],
        "code": args["code"],
        "reason": "This device does not share keys with unverified devices.",
    }
    message = ToDeviceMessage("m.room_key.withheld", args["user_id"], args["device_id"], content)
    peer.require(await client.to_device(message))
    return {"session_id": session.id}


async def ext_sync_verify_device(peer, args):
    device = await ensure_device(peer, args["user_id"], args["device_id"])
    peer.client.verify_device(device)
    return {"verified": True}


def key_requests(response, own_user):
    for event in response.to_device_events:
        source = getattr(event, "source", None) or {}
        content = source.get("content") or {}
        if source.get("type") != "m.room_key_request" or source.get("sender") != own_user:
            continue
        if content.get("action") != "request":
            continue
        body = content.get("body") or {}
        yield content.get("requesting_device_id"), body.get("room_id"), body.get("session_id")


async def ext_sync_answer_key_requests(peer, args):
    client = peer.client
    expect = args["expect"]
    answered = 0
    while answered < expect:
        response = peer.require(await client.sync(timeout=LONG_POLL_MILLISECONDS))
        messages = []
        for device_id, room_id, session_id in key_requests(response, client.user_id):
            group = next((s for s in client.olm.inbound_group_store if s.room_id == room_id and s.id == session_id), None)
            if group is None or device_id is None:
                continue
            device = await ensure_device(peer, client.user_id, device_id)
            session = await ensure_session(peer, device)
            messages.append(client.olm._encrypt_forwarding_key(room_id, group, session, device))
        for message in messages:
            peer.require(await client.to_device(message))
        answered += len(messages)
    return {"answered": answered}


def register(peer):
    peer.commands["ext_sync_send_withheld"] = ext_sync_send_withheld
    peer.commands["ext_sync_release_held"] = ext_sync_release_held
    peer.commands["ext_sync_block_device"] = ext_sync_block_device
    peer.commands["ext_sync_send_withheld_notice"] = ext_sync_send_withheld_notice
    peer.commands["ext_sync_verify_device"] = ext_sync_verify_device
    peer.commands["ext_sync_answer_key_requests"] = ext_sync_answer_key_requests
