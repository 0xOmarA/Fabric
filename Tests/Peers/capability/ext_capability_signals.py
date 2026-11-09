"""Live signals for the nio base peer of the capability tests (PLAN W15.2): typing, presence and read receipts, sent
the way a nio client sends them and read back from nio's own sync handling, so none of this shares code with Fabric.

Loaded with ``--extensions Tests/Peers/capability``. The read syncs once without waiting (1 ms at the server), so it
answers what the server holds now: a capability test reads after the app came to rest, never waiting for a signal.

ext_capability_typing     {"room": id, "typing": bool}
                          nio's ``room_typing`` (``PUT /typing``), with the server's own 30 s timeout while typing.
ext_capability_presence   {"presence": state, "status_msg": text?}
                          nio's ``set_presence`` (``PUT /presence``); nio's later syncs carry the same state.
ext_capability_read       {"room": id, "event_id": e}
                          an unthreaded ``m.read`` receipt: ``POST /receipt/m.read/{e}`` with an empty body, as a
                          client that knows no threads sends it.
ext_capability_seen       {"room": id}
                          one sync, then what nio holds of the room: ``{"typing": [user], "receipts": [{"user": u,
                          "event_id": e, "thread": t?}], "presence": [{"user": u, "presence": state}]}``, the receipts
                          unthreaded and threaded alike, the presence of every member nio knows in the room.
"""

from urllib.parse import quote

from peer import PeerError

# The typing notice's timeout, the server's own default: the test stops it, never waits for it to lapse.
TYPING_TIMEOUT_MILLISECONDS = 30_000


async def ext_capability_typing(peer, args):
    peer.require(await peer.client.room_typing(args["room"], bool(args["typing"]), timeout=TYPING_TIMEOUT_MILLISECONDS))
    return {}


async def ext_capability_presence(peer, args):
    peer.require(await peer.client.set_presence(args["presence"], args.get("status_msg")))
    return {}


async def ext_capability_read(peer, args):
    client = peer.client
    path = f"/_matrix/client/v3/rooms/{quote(args['room'], safe='')}/receipt/m.read/{quote(args['event_id'], safe='')}"
    response = await client.send(
        "POST", path, data="{}", headers={"Content-Type": "application/json", "Authorization": f"Bearer {client.access_token}"}
    )
    if response.status != 200:
        raise PeerError("matrix", await response.text() or "matrix error", status=response.status)
    return {}


async def ext_capability_seen(peer, args):
    client = peer.client
    peer.require(await client.sync(timeout=1))
    room = client.rooms.get(args["room"])
    if room is None:
        return {"typing": [], "receipts": [], "presence": []}
    receipts = [
        {"user": user, "event_id": receipt.event_id, "thread": None} for user, receipt in sorted(room.read_receipts.items())
    ]
    for user, threads in sorted(room.threaded_read_receipts.items()):
        for thread, receipt in sorted(threads.items()):
            receipts.append({"user": user, "event_id": receipt.event_id, "thread": thread})
    presence = [{"user": user, "presence": member.presence} for user, member in sorted(room.users.items())]
    return {"typing": list(room.typing_users), "receipts": receipts, "presence": presence}


def register(peer):
    peer.commands["ext_capability_typing"] = ext_capability_typing
    peer.commands["ext_capability_presence"] = ext_capability_presence
    peer.commands["ext_capability_read"] = ext_capability_read
    peer.commands["ext_capability_seen"] = ext_capability_seen
