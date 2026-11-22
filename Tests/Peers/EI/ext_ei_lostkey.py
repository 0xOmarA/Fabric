"""EI lost-key commands for the nio base peer (the owner's report 9, 2026-11-22): a recipient device that had a room
key and lost it asks the sender's device for it again, as the specification has a client do after its Olm channel
broke (end_to_end_encryption.md, "Clients should attempt to mitigate loss of the undecryptable messages").

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/EI``. Commands:

ext_ei_lose_and_ask  {"room": id, "session_id": id, "user_id": id, "device_id": id, "request_id": text}
                     drop nio's inbound Megolm session ``session_id`` of the room, then send a plaintext
                     ``m.room_key_request`` for it to that device of that user; returns {"dropped"}.
ext_ei_holds_session  {"room": id, "session_id": id}
                     whether nio holds the inbound Megolm session ``session_id`` of the room; returns {"held"}.
"""


async def ext_ei_lose_and_ask(peer, args):
    room, session_id = args["room"], args["session_id"]
    store = peer.client.olm.inbound_group_store
    dropped = 0
    sender_keys = list(store[room].keys())
    for sender_key in sender_keys:
        if store[room][sender_key].pop(session_id, None) is not None:
            dropped += 1
    content = {
        "action": "request",
        "body": {"algorithm": "m.megolm.v1.aes-sha2", "room_id": room, "session_id": session_id},
        "request_id": args["request_id"],
        "requesting_device_id": peer.client.device_id,
    }
    await peer.call(
        "send_to_device",
        {"user_id": args["user_id"], "device_id": args["device_id"], "type": "m.room_key_request", "content": content},
    )
    return {"dropped": dropped}


async def ext_ei_holds_session(peer, args):
    store = peer.client.olm.inbound_group_store
    room, session_id = args["room"], args["session_id"]
    held = any(session_id in sessions for sessions in store[room].values())
    return {"held": held}


def register(peer):
    peer.commands["ext_ei_lose_and_ask"] = ext_ei_lose_and_ask
    peer.commands["ext_ei_holds_session"] = ext_ei_holds_session
