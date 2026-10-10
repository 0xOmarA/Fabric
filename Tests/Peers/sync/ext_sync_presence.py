"""Presence reads for the nio base peer (DC 12.1 ``sync.presence``, ``presence.yaml``, ``presence.md``).

Loaded by ``nio/peer.py`` from the extension folder ``Tests/Peers/sync``. The read is nio's own
``AsyncClient.get_presence`` (``GET /presence/{userId}/status``), so none of this shares code with Fabric. Commands:

ext_sync_get_presence   {"user_id": u}
                        the presence the server reports for ``u``. Returns ``{"presence": state,
                        "currently_active": bool?}``; a matrix error is raised as a ``PeerError``.
"""


async def ext_sync_get_presence(peer, args):
    response = peer.require(await peer.client.get_presence(args["user_id"]))
    return {"presence": response.presence, "currently_active": response.currently_active}


def register(peer):
    peer.commands["ext_sync_get_presence"] = ext_sync_get_presence
