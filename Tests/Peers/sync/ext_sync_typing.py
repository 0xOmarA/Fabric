"""Typing-notice observation for the nio base peer (DC 12.1 ``sync.typing``, ``typing_notifications.md``).

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/sync``. The ``m.typing`` ephemeral events are
parsed by nio's own sync handling (``MatrixRoom.typing_users``), so none of this shares code with Fabric. Commands:

ext_sync_wait_typing   {"room": id, "user_id": u, "typing": bool}
                       sync until the room's latest ``m.typing`` lists ``u`` (``typing`` true) or does not
                       (``typing`` false). Each sync is a long poll the server answers when the room's typing
                       notice changes (``LONG_POLL_MILLISECONDS`` is the server's timeout, never a deadline of the
                       command): the command ends on the notice, never on time, and a notice that never comes
                       leaves it to the runner's no-progress watchdog (docs/TESTING.md section 2, Waiting). Returns
                       ``{"matched": true, "users": [user]}`` with the users of the typing notice nio applied.
"""

# The server timeout of each long poll: the server answers as soon as the room's typing notice changes, so this only
# bounds how long one empty answer takes before the next long poll.
LONG_POLL_MILLISECONDS = 30_000


async def ext_sync_wait_typing(peer, args):
    client = peer.client
    room_id = args["room"]
    user_id = args["user_id"]
    wanted = args["typing"]
    while True:
        room = client.rooms.get(room_id)
        users = list(room.typing_users) if room is not None else []
        if room is not None and (user_id in users) == wanted:
            return {"matched": True, "users": users}
        peer.require(await client.sync(timeout=LONG_POLL_MILLISECONDS))


def register(peer):
    peer.commands["ext_sync_wait_typing"] = ext_sync_wait_typing
