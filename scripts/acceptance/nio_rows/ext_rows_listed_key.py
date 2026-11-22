"""Publish a real peer's first signed listing with the extra Ed25519 entry from ListedDeviceShapesTests."""


def register(peer):
    """Registers the fixture used before this device's first sync."""
    peer.commands["ext_rows_listed_key"] = publish


async def publish(peer, args):
    """Publishes the device's ordinary keys, one-time keys, and the signed extra key entry."""
    client = peer.client
    olm = client.olm
    share = olm.share_keys

    def with_extra():
        """Re-signs the augmented list using the same live device's identity key."""
        upload = share()
        listing = upload["device_keys"]
        listing.pop("signatures")
        listing["keys"]["ed25519:OLDDEVICE"] = "lEuiRJBit0IG6nUf5pUzWTUEsRVVe/HJkoKuEww9ULI"
        signature = olm.sign_json(listing)
        listing["signatures"] = {client.user_id: {f"ed25519:{client.device_id}": signature}}
        return upload

    olm.share_keys = with_extra
    try:
        peer.require(await client.keys_upload())
    finally:
        olm.share_keys = share
    return {}
