"""D12. Fabric's encrypted send reaches a peer whose signed device listing includes another Ed25519 entry."""

from __future__ import annotations

import secrets

import kit
import nio_peers
import rows_d1_d2 as d
import steps
from kit import Fail, Row, row


class ListedPeer(nio_peers.NioPeer):
    """A device that uploads the fixture before the host's first sync would publish its ordinary keys."""

    def call(self, command: str, timeout: float = 60, **args):
        """Adds the extra signed key on login, then drives the peer normally."""
        answer = super().call(command, timeout, **args)
        if command == "login":
            super().call("ext_rows_listed_key", timeout)
        return answer


def read_warning(app: kit.App) -> list[str]:
    """The notices at the composer that say the other device cannot read this send."""
    phrases = ("can't read what you send", "cannot read what you send",
               "won't get what you send", "what you send here may not reach")
    return [text for text in app.texts() if any(phrase in text.casefold() for phrase in phrases)]


@row("D12", "A device with an extra signed key entry reads messages from Fabric", unlocked=True)
def d12(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    peer = nio_peers.NioHost(t, extensions=[nio_peers.ROWS_EXTENSION], peer_class=ListedPeer).open(bob)
    keys = alice.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {bob.user_id: [peer.device_id]}})
    listing = keys["device_keys"][bob.user_id][peer.device_id]
    t.check(set(listing["keys"]) == {f"ed25519:{peer.device_id}", f"curve25519:{peer.device_id}", "ed25519:OLDDEVICE"},
            "the server lists the peer's two device keys and the extra Ed25519 entry covered by its own signature")
    name = f"Cabin notes {secrets.token_hex(3)}"
    room = peer.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    alice.join(room)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    d.open_room_by_name(t, app, name)
    warnings = set(read_warning(app))
    text = f"Read this note {secrets.token_hex(4)}"
    d.send(app, text)
    def decrypted_message():
        """Reads the composer warning while the independent peer waits for the encrypted send."""
        warnings.update(read_warning(app))
        return peer.find_message(room, lambda message: message.get("body") == text and message.get("sender") == alice.user_id)

    try:
        received = t.wait("the peer to read the exact message from Fabric", decrypted_message, 45)
    except Fail as failure:
        warnings.update(read_warning(app))
        evidence = d.what_was_sent(t, app, peer, bob, room, alice.user_id, text)
        raise Fail(f"{failure}; composer warnings: {sorted(warnings)}; {evidence}") from None
    sent = [event for event in bob.messages(room) if event.get("event_id") == received.get("event_id")]
    t.check(received.get("decrypted") and len(sent) == 1 and sent[0]["type"] == "m.room.encrypted",
            "the recipient read the exact message that the server holds only in encrypted form")
    warnings.update(read_warning(app))
    t.check(not warnings, f"Fabric shows no warning that this device cannot read the send: {sorted(warnings)}")
