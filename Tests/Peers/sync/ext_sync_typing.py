"""Typing-notice observation for the nio base peer (DC 12.1 ``sync.typing``, ``typing_notifications.md``).

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/sync``. The ``m.typing`` ephemeral events are
parsed by nio's own sync handling (``MatrixRoom.typing_users``), so none of this shares code with Fabric. Commands:

ext_sync_wait_typing   {"room": id, "user_id": u, "typing": bool, "timeout_ms": t?}
                       sync until the room's latest ``m.typing`` lists ``u`` (``typing`` true) or does not
                       (``typing`` false), or ``t`` (default 30000) passed. Returns ``{"matched": bool,
                       "users": [user]}`` with the users of the last typing notice nio applied.
"""

import time


async def ext_sync_wait_typing(peer, args):
    client = peer.client
    room_id = args["room"]
    user_id = args["user_id"]
    wanted = args["typing"]
    deadline = time.monotonic() + args.get("timeout_ms", 30000) / 1000
    while True:
        room = client.rooms.get(room_id)
        users = list(room.typing_users) if room is not None else []
        if room is not None and (user_id in users) == wanted:
            return {"matched": True, "users": users}
        if time.monotonic() >= deadline:
            return {"matched": False, "users": users}
        peer.require(await client.sync(timeout=1000))


def register(peer):
    peer.commands["ext_sync_wait_typing"] = ext_sync_wait_typing
