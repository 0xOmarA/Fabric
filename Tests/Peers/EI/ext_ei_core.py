"""EI core commands for the nio base peer (EI 4.4): the parts of nio's Olm machine the E2EE core tests steer.

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/EI``. Commands:

ext_ei_rotate  {"room": id}  forget nio's outbound Megolm session of the room, so the next send creates a new
                             session and shares its key over nio's existing Olm sessions.
ext_ei_share_state  {"room": id, "user_id": id}
                             what nio knows of ``user_id``'s devices and whom its current outbound Megolm session
                             of the room went to: {"devices": [{"device_id", "olm_session": bool}],
                             "shared_with": [device IDs of ``user_id``], "session_id": id or null}.
ext_ei_hold_key  {"room": id}
                             start a new outbound Megolm session of the room that nio counts as shared with no one,
                             so the next sends are encrypted under it while no device receives its key; keeps the
                             key at index 0 for ``ext_ei_send_held_key``; returns {"session_id"}.
ext_ei_send_held_key  {"room": id, "user_id": id, "device_id": id}
                             send the held key of the room (index 0) to that one device as ``m.room_key`` over nio's
                             Olm session with it (one claimed first when there is none); returns {"session_id"}.
"""


async def ext_ei_rotate(peer, args):
    room = args["room"]
    removed = peer.client.olm.outbound_group_sessions.pop(room, None)
    return {"rotated": removed is not None}


async def ext_ei_share_state(peer, args):
    machine = peer.client.olm
    user_id = args["user_id"]
    devices = [
        {"device_id": device.id, "olm_session": machine.session_store.get(device.curve25519) is not None}
        for device in machine.device_store.active_user_devices(user_id)
    ]
    session = machine.outbound_group_sessions.get(args["room"])
    shared = [] if session is None else sorted(d for u, d in session.users_shared_with if u == user_id)
    return {"devices": devices, "shared_with": shared, "session_id": None if session is None else session.id}


async def ext_ei_hold_key(peer, args):
    room = args["room"]
    machine = peer.client.olm
    if room not in peer.client.rooms:
        await peer.call("sync_once", {})
    machine.outbound_group_sessions.pop(room, None)
    machine.create_outbound_group_session(room)
    session = machine.outbound_group_sessions[room]
    session.shared = True
    held = getattr(peer, "ei_held_keys", {})
    held[room] = {"session_id": session.id, "session_key": session.session_key}
    peer.ei_held_keys = held
    return {"session_id": session.id}


async def ext_ei_send_held_key(peer, args):
    room = args["room"]
    key = getattr(peer, "ei_held_keys", {})[room]
    content = {
        "algorithm": "m.megolm.v1.aes-sha2",
        "room_id": room,
        "session_id": key["session_id"],
        "session_key": key["session_key"],
    }
    await peer.call(
        "send_to_device",
        {"user_id": args["user_id"], "device_id": args["device_id"], "type": "m.room_key", "content": content, "encrypted": True},
    )
    return {"session_id": key["session_id"]}


def register(peer):
    peer.commands["ext_ei_rotate"] = ext_ei_rotate
    peer.commands["ext_ei_share_state"] = ext_ei_share_state
    peer.commands["ext_ei_hold_key"] = ext_ei_hold_key
    peer.commands["ext_ei_send_held_key"] = ext_ei_send_held_key
