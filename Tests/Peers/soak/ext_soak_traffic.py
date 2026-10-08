"""Soak traffic for the nio base peer (W11.1, PN-S28): nio sends the agent soak's messages, many per command line, so a
million events cost a few hundred command lines instead of a million.

Loaded with ``--extensions Tests/Peers/soak``. Every message goes through nio's own ``room_send`` with a transaction
ID of nio's choosing, so each one is a new event at the server.

    -> {"id": 9, "cmd": "ext_soak_send", "args": {"rooms": ["!a:fabric.test", "!b:fabric.test"], "per_room": 5,
                                                   "label": "batch 3", "width": 8}}
    <- {"id": 9, "ok": true, "result": {"sent": 10, "newest": {"!a:fabric.test": "$e1", "!b:fabric.test": "$e2"}}}

Commands: ext_soak_send.
"""

import asyncio


def register(peer):
    peer.commands["ext_soak_send"] = send


async def send(peer, args):
    """Sends ``per_room`` text messages ``<label> room <i> message <k>`` to each of ``rooms`` in order within a room,
    ``width`` rooms at a time; answers how many were sent and the event ID of each room's newest message."""
    rooms = list(args["rooms"])
    per_room = int(args["per_room"])
    label = str(args.get("label", "soak"))
    gate = asyncio.Semaphore(max(int(args.get("width", 8)), 1))
    newest = {}

    async def fill(index, room):
        async with gate:
            for message in range(per_room):
                result = await peer._send(room, "m.room.message", {"msgtype": "m.text", "body": f"{label} room {index} message {message}"})
                newest[room] = result["event_id"]

    await asyncio.gather(*(fill(index, room) for index, room in enumerate(rooms)))
    return {"sent": per_room * len(rooms), "newest": newest}
