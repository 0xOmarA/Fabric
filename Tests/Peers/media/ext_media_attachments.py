"""Media commands for the nio base peer (W4.4, ES 4.1): nio uploads files the way a nio client sends them.

Loaded with ``--extensions Tests/Peers/media``. nio's ``upload`` streams the bytes to the homeserver; with
``encrypt`` they are first encrypted by ``nio.crypto.attachments.encrypt_attachment``, so the ``EncryptedFile``
Fabric opens was produced by an implementation Fabric did not write. ``flip_byte`` changes one byte of the
ciphertext after nio computed its hash, which is what a corrupted or substituted file looks like to a
recipient (C61): the event's ``hashes.sha256`` no longer matches what the server serves.

    -> {"id": 3, "cmd": "ext_media_upload", "args": {"path": "<run folder>/a.png", "encrypt": true, "flip_byte": 40}}
    <- {"id": 3, "ok": true, "result": {"content_uri": "mxc://...", "file": {"url": ..., "key": ..., ...}}}

Commands: ext_media_upload.
"""

from pathlib import Path

from nio.crypto.attachments import encrypt_attachment


def register(peer):
    peer.commands["ext_media_upload"] = upload


async def upload(peer, args):
    """Uploads the file at ``path``, encrypted when ``encrypt`` is true, with one ciphertext byte flipped when
    ``flip_byte`` names an offset; answers the content URI and, when encrypted, the ``EncryptedFile``."""
    data = Path(args["path"]).read_bytes()
    encrypted = bool(args.get("encrypt", False))
    keys = None
    if encrypted:
        data, keys = encrypt_attachment(data)
        flip = args.get("flip_byte")
        if flip is not None:
            altered = bytearray(data)
            altered[int(flip)] ^= 0x01
            data = bytes(altered)
    content_type = "application/octet-stream" if encrypted else args.get("content_type", "application/octet-stream")
    response, _ = await peer.client.upload(lambda *_: data, content_type=content_type, filesize=len(data))
    peer.require(response)
    result = {"content_uri": response.content_uri}
    if keys is not None:
        result["file"] = {"url": response.content_uri, **keys}
    return result
