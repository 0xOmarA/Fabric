"""EI core commands for the nio base peer (EI 4.4): the parts of nio's Olm machine the E2EE core tests steer.

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/EI``. Commands:

ext_ei_rotate  {"room": id}  forget nio's outbound Megolm session of the room, so the next send creates a new
                             session and shares its key over nio's existing Olm sessions.
"""


async def ext_ei_rotate(peer, args):
    room = args["room"]
    removed = peer.client.olm.outbound_group_sessions.pop(room, None)
    return {"rotated": removed is not None}


def register(peer):
    peer.commands["ext_ei_rotate"] = ext_ei_rotate
