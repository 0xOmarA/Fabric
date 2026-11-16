"""The room keys a nio device holds, for the rows that search an app's logs for them (J2): every inbound Megolm session
exported at its first known index, and every outbound session's key, as the device holds them now.

Loaded with the extension folder scripts/acceptance/nio_rows (`nio_peers.ROWS_EXTENSION`).

    -> {"id": 4, "peer": "p1", "cmd": "ext_rows_keys", "args": {}}
    <- {"id": 4, "peer": "p1", "ok": true, "result": {"inbound": [{"room", "session_id", "export"}],
                                                      "outbound": [{"room", "session_id", "key"}]}}

    -> {"id": 5, "peer": "p1", "cmd": "ext_rows_token", "args": {}}
    <- {"id": 5, "peer": "p1", "ok": true, "result": {"access_token": "...", "device_id": "..."}}

Commands: ext_rows_keys, ext_rows_token (the device's own access token, which a row searches the logs for).
"""


def register(peer):
    peer.commands["ext_rows_keys"] = keys
    peer.commands["ext_rows_token"] = token


async def keys(peer, args):
    olm = peer.client.olm
    inbound = [{"room": s.room_id, "session_id": s.id, "export": s.export_session(s.first_known_index)}
               for s in olm.inbound_group_store]
    outbound = [{"room": room, "session_id": s.id, "key": s.session_key}
                for room, s in olm.outbound_group_sessions.items()]
    return {"inbound": inbound, "outbound": outbound}


async def token(peer, args):
    return {"access_token": peer.client.access_token, "device_id": peer.client.device_id}
