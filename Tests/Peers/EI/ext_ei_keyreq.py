"""EI key-request commands for the nio base peer (EI 1.22, 4.4): a device that asks another device for a room key, and a
record of what reached this device over Olm, so a test reads which device was sent which key.

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/EI``. The request is the spec's plaintext
``m.room_key_request`` built here; the record wraps nio's own Olm machine, so every payload this device decrypted is kept
before nio decides whether to use it (nio drops a forwarded key it did not ask for through its own API). Only the device
a payload was encrypted for can decrypt it, so a payload in this record was sent to this device. Commands:

ext_ei_keyreq_watch    {}  start recording every Olm payload this device decrypts (idempotent).
ext_ei_keyreq_ask      {"user_id": u, "device_id": d, "room": id, "session_id": s}  send ``m.room_key_request`` for that
                       session to ``d`` of ``u`` as this device; returns {"request_id"}.
ext_ei_keyreq_received {}  the recorded payloads: ``type``, ``sender``, ``sender_key`` and, for room keys, ``room_id``,
                       ``session_id`` and the first message index of the key (``first_index``).
ext_ei_keyreq_send_current_key  {"room": id, "user_id": u, "device_id": d}  send ``m.room_key`` of this peer's current
                       outbound session of ``room`` at its current index (the messages sent so far stay closed to the
                       receiver) to that one device over Olm; returns {"session_id", "index"}.
"""

import base64
import uuid


def key_index(session_key):
    """The message index a Megolm session key or export starts at: bytes 1 to 4, big-endian."""
    try:
        raw = base64.b64decode(session_key + "=" * (-len(session_key) % 4))
        return int.from_bytes(raw[1:5], "big")
    except (ValueError, TypeError):
        return None


async def ext_ei_keyreq_watch(peer, args):
    machine = peer.client.olm
    if getattr(peer, "ei_keyreq_received", None) is not None:
        return {}
    peer.ei_keyreq_received = []
    original = machine._handle_olm_event

    def recording(sender, sender_key, payload):
        content = payload.get("content", {}) if isinstance(payload, dict) else {}
        peer.ei_keyreq_received.append({
            "type": payload.get("type") if isinstance(payload, dict) else None,
            "sender": sender,
            "sender_key": sender_key,
            "room_id": content.get("room_id"),
            "session_id": content.get("session_id"),
            "first_index": key_index(content["session_key"]) if "session_key" in content else None,
        })
        return original(sender, sender_key, payload)

    machine._handle_olm_event = recording
    return {}


async def ext_ei_keyreq_ask(peer, args):
    request_id = uuid.uuid4().hex
    content = {
        "action": "request",
        "body": {"algorithm": "m.megolm.v1.aes-sha2", "room_id": args["room"], "session_id": args["session_id"]},
        "request_id": request_id,
        "requesting_device_id": peer.client.device_id,
    }
    await peer.call(
        "send_to_device",
        {"user_id": args["user_id"], "device_id": args["device_id"], "type": "m.room_key_request", "content": content},
    )
    return {"request_id": request_id}


async def ext_ei_keyreq_received(peer, args):
    return {"received": list(getattr(peer, "ei_keyreq_received", None) or [])}


async def ext_ei_keyreq_send_current_key(peer, args):
    room = args["room"]
    session = peer.client.olm.outbound_group_sessions[room]
    content = {
        "algorithm": "m.megolm.v1.aes-sha2",
        "room_id": room,
        "session_id": session.id,
        "session_key": session.session_key,
    }
    await peer.call(
        "send_to_device",
        {"user_id": args["user_id"], "device_id": args["device_id"], "type": "m.room_key", "content": content, "encrypted": True},
    )
    return {"session_id": session.id, "index": session.message_index}


def register(peer):
    for name, command in list(globals().items()):
        if name.startswith("ext_ei_keyreq_"):
            peer.commands[name] = command
