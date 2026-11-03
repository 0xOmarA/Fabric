"""nio as the decryption oracle of Fabric's encrypted sends, with no homeserver (DC 12.4, EI 1.17; docs/TESTING.md 2,
"Servers"): the peer's nio client is logged in from an access token only (``restore_login`` never asks the server), so
its Olm account exists, and a test carries everything else by hand. It publishes the device's keys itself (the
``device_keys`` and ``one_time_keys`` nio signs, uploaded by the test to the in-process homeserver), and hands this
command the to-device events the server queued for the device and the room events to open. nio decrypts the Olm
messages with its own code (room keys are stored as nio stores them) and then each Megolm event, so what Fabric sent
is opened by an implementation Fabric did not write. Every answer is computed from the request alone: nothing waits.

Loaded with ``--extensions Tests/Peers/send``.

    -> {"id": 3, "cmd": "ext_send_keys", "args": {}}
    <- {"id": 3, "ok": true, "result": {"device_keys": {...}, "one_time_keys": {...}}}
    -> {"id": 4, "cmd": "ext_send_published", "args": {}}
    -> {"id": 5, "cmd": "ext_send_open", "args": {"room_id": "!r:fabric.test", "to_device": [{...}], "events": [{...}]}}
    <- {"id": 5, "ok": true, "result": {"room_keys": ["<session id>"], "messages": [{"event_id": "$e", "decrypted": true,
        "type": "m.room.message", "body": "hi", "content": {...}, "session_id": "<session id>"}]}}

An event nio cannot open is reported with ``"decrypted": false`` and nio's reason, never as a failed command.

Commands: ext_send_keys, ext_send_published, ext_send_open.
"""

import nio


def register(peer):
    peer.commands["ext_send_keys"] = keys
    peer.commands["ext_send_published"] = published
    peer.commands["ext_send_open"] = open_events


async def keys(peer, args):
    """The device keys and one-time keys nio would upload for this device, signed by its Olm account."""
    return peer.client.olm.share_keys()


async def published(peer, args):
    """Marks the keys ``ext_send_keys`` returned as uploaded, as nio does after a ``keys/upload`` it sent itself."""
    peer.client.olm.mark_keys_as_published()
    return {}


async def open_events(peer, args):
    """Decrypts ``to_device`` (Olm, storing the room keys they carry) and then each event of ``events`` in ``room_id``
    (Megolm), in order; answers the session IDs of the room keys received and one entry per event, with the plaintext's
    type, whole content and, when nio reads one, body for an event nio opened."""
    olm = peer.client.olm
    room_keys = []
    for source in args.get("to_device", []):
        event = nio.ToDeviceEvent.parse_encrypted_event(source)
        if not isinstance(event, nio.OlmEvent):
            continue
        decrypted = olm.decrypt_event(event)
        if isinstance(decrypted, nio.RoomKeyEvent):
            room_keys.append(decrypted.session_id)
    room_id = args["room_id"]
    messages = []
    for source in args.get("events", []):
        event = nio.Event.parse_encrypted_event(source)
        entry = {"event_id": source.get("event_id"), "session_id": source.get("content", {}).get("session_id")}
        if not isinstance(event, nio.MegolmEvent):
            messages.append({**entry, "decrypted": False, "reason": f"not a Megolm event: {type(event).__name__}"})
            continue
        event.room_id = room_id
        try:
            opened = olm.decrypt_megolm_event(event, room_id)
        except nio.EncryptionError as error:
            messages.append({**entry, "decrypted": False, "reason": str(error)})
            continue
        message = {**entry, "decrypted": True, "type": opened.source.get("type"), "content": opened.source.get("content")}
        body = getattr(opened, "body", None)
        if body is not None:
            message["body"] = body
        messages.append(message)
    return {"room_keys": room_keys, "messages": messages}
