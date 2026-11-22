"""Publish a real peer's first listing with a member added after its own signature, so the signature no longer holds."""


def register(peer):
    """Registers the fixture used before this device's first sync."""
    peer.commands["ext_rows_bad_signature"] = publish


async def publish(peer, args):
    """Publishes the device's ordinary keys and one-time keys, its listing changed after it was signed."""
    client = peer.client
    olm = client.olm
    share = olm.share_keys

    def tampered():
        """The device's own upload with one member added after the device signed it."""
        upload = share()
        upload["device_keys"]["org.example.added_later"] = "not covered by the signature"
        return upload

    olm.share_keys = tampered
    try:
        peer.require(await client.keys_upload())
    finally:
        olm.share_keys = share
    return {}
