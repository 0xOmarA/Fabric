"""Media commands for the nio base peer (W7.1, DC 12.5): nio downloads what Fabric uploaded and, for an encrypted
room, decrypts it with nio's own attachment code, so the file Fabric staged and uploaded is checked by an
implementation Fabric did not write.

Loaded with ``--extensions Tests/Peers/send``. The download goes through the authenticated media endpoint with the
peer's access token (tuwunel serves no legacy media in the harness).

    -> {"id": 4, "cmd": "ext_send_fetch", "args": {"url": "mxc://x/abc", "file": {"key": {...}, "iv": ..., "hashes": {...}}}}
    <- {"id": 4, "ok": true, "result": {"sha256": "<hex of the plaintext>", "length": 1234}}

With ``"include_bytes": true`` the result also carries ``"base64"``, the plaintext nio decrypted, so a test can read
what a receiver got (agent access's GPS check, AA 7.7).

Commands: ext_send_fetch.
"""

import base64
import hashlib

from nio.crypto.attachments import decrypt_attachment


def register(peer):
    peer.commands["ext_send_fetch"] = fetch


async def fetch(peer, args):
    """Downloads ``url`` and decrypts it with the ``file`` (an ``EncryptedFile``) when one is given; answers the
    SHA-256 hex digest and the length of the plaintext, and the plaintext itself when ``include_bytes`` is true."""
    server, media = args["url"][len("mxc://"):].split("/", 1)
    response = await peer.client.send(
        "GET",
        f"/_matrix/client/v1/media/download/{server}/{media}",
        headers={"Authorization": f"Bearer {peer.client.access_token}"},
    )
    if response.status != 200:
        raise RuntimeError(f"download answered {response.status}")
    data = await response.read()
    encrypted = args.get("file")
    if encrypted is not None:
        data = decrypt_attachment(data, encrypted["key"]["k"], encrypted["hashes"]["sha256"], encrypted["iv"])
    result = {"sha256": hashlib.sha256(data).hexdigest(), "length": len(data)}
    if args.get("include_bytes"):
        result["base64"] = base64.b64encode(data).decode("ascii")
    return result
