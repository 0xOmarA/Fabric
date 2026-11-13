"""Row C1's nio peer commands: how matrix-nio reads a media event Fabric sent, and what it downloads for it.

ext_c1_parse     {"source": <event>}  nio's own parse of the event: its class (RoomMessageImage, RoomMessageFile,
                                      RoomMessageVideo, RoomMessageAudio, ...), its url and the info nio keeps.
ext_c1_download  {"mxc": "mxc://..."} the bytes the server serves for it on the authenticated media endpoint, fetched
                                      through nio's own HTTP session with the peer's access token: their length,
                                      SHA-256 and content type (the bytes themselves stay in the peer).
"""

import hashlib
import urllib.parse

import nio


async def ext_c1_parse(peer, args):
    event = nio.Event.parse_event(args["source"])
    return {
        "class": type(event).__name__,
        "url": getattr(event, "url", None),
        "body": getattr(event, "body", None),
        "info": (args["source"].get("content") or {}).get("info"),
    }


async def ext_c1_download(peer, args):
    mxc = args["mxc"]
    if not mxc.startswith("mxc://"):
        raise ValueError(f"not an mxc URI: {mxc!r}")
    server, _, media = mxc[len("mxc://"):].partition("/")
    path = (f"/_matrix/client/v1/media/download/{urllib.parse.quote(server, safe='')}/"
            f"{urllib.parse.quote(media, safe='')}")
    response = await peer.client.send("GET", path, headers={"Authorization": f"Bearer {peer.client.access_token}"})
    data = await response.read()
    if response.status != 200:
        raise ValueError(f"GET {path} answered {response.status}: {data[:200]!r}")
    return {"length": len(data), "sha256": hashlib.sha256(data).hexdigest(),
            "content_type": response.headers.get("Content-Type", "")}


def register(peer):
    peer.commands["ext_c1_parse"] = ext_c1_parse
    peer.commands["ext_c1_download"] = ext_c1_download
