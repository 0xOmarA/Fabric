"""Key-file and decryption commands for the acceptance runner's nio peers (scripts/acceptance/peers.py), loaded by
Tests/Peers/nio/peer_host.py from this folder. They call nio's own code, so the app's key export and import and its
encryption are checked against an implementation Fabric did not write. Commands:

ext_acc_export_keys   {"path", "passphrase"}  nio's exporter writes every Megolm session the peer holds to `path`.
ext_acc_import_keys   {"path", "passphrase"}  nio's importer reads a key export into the peer's store; answers how
                                              many sessions the peer holds before and after.
ext_acc_decrypt_room  {"room", "limit"?}      pages the room backwards from the newest event and decrypts every
                                              `m.room.encrypted` event with the sessions the peer holds now; answers
                                              [{event_id, sender, session_id, decrypted, type, body, content}].
ext_acc_sessions      {}                      the (room, session id) of every inbound Megolm session the peer holds.
"""

import nio


def sessions(peer):
    return [{"room_id": s.room_id, "session_id": s.id} for s in peer.client.olm.inbound_group_store]


async def ext_acc_export_keys(peer, args):
    await peer.client.export_keys(args["path"], args["passphrase"], count=int(args.get("rounds", 10000)))
    return {"sessions": sessions(peer)}


async def ext_acc_import_keys(peer, args):
    before = len(sessions(peer))
    await peer.client.import_keys(args["path"], args["passphrase"])
    return {"before": before, "after": len(sessions(peer)), "sessions": sessions(peer)}


async def ext_acc_sessions(peer, args):
    return {"sessions": sessions(peer)}


async def ext_acc_decrypt_room(peer, args):
    client = peer.client
    response = await client.room_messages(args["room"], start="", limit=int(args.get("limit", 100)),
                                          direction=nio.MessageDirection.back)
    if isinstance(response, nio.ErrorResponse):
        raise RuntimeError(f"room_messages failed: {response}")
    found = []
    for event in response.chunk:
        source = getattr(event, "source", {}) or {}
        was_encrypted = isinstance(event, nio.MegolmEvent) or bool(getattr(event, "decrypted", False))
        if not was_encrypted:
            continue
        entry = {"event_id": getattr(event, "event_id", None), "sender": getattr(event, "sender", None),
                 "session_id": getattr(event, "session_id", None), "decrypted": False}
        decrypted = event
        if isinstance(event, nio.MegolmEvent):
            try:
                decrypted = client.decrypt_event(event)
            except Exception as error:  # an undecryptable event is a reported answer
                entry["error"] = f"{type(error).__name__}: {error}"
                decrypted = None
        if decrypted is not None and not isinstance(decrypted, nio.MegolmEvent):
            body = getattr(decrypted, "source", {}) or {}
            entry.update(decrypted=True, type=body.get("type"), body=getattr(decrypted, "body", None),
                         content=body.get("content"))
        found.append(entry)
    return {"events": found}


def register(peer):
    peer.commands["ext_acc_export_keys"] = ext_acc_export_keys
    peer.commands["ext_acc_import_keys"] = ext_acc_import_keys
    peer.commands["ext_acc_sessions"] = ext_acc_sessions
    peer.commands["ext_acc_decrypt_room"] = ext_acc_decrypt_room
